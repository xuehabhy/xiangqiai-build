#import "PikafishBridge.h"

#include <atomic>
#include <memory>
#include <string>

#include "EngineCore.hpp"

@implementation PKCandidate
@end

namespace {
NSString *toNSString(const std::string& s) {
    return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

std::string toSTDString(NSString *s) {
    const char *c = s.UTF8String;
    return c ? std::string(c) : std::string();
}
}  // namespace

@implementation PikafishBridge {
    std::unique_ptr<XiangqiEngine::EngineCore> _core;
    dispatch_queue_t _queue;
    std::atomic<unsigned long long> _latestGeneration;
}

- (nullable instancetype)initWithNNUEPath:(NSString *)nnuePath
                                 threads:(NSInteger)threads
                                  hashMB:(NSInteger)hashMB
                                   error:(NSError *_Nullable *_Nullable)error {
    self = [super init];
    if (!self) return nil;

    // Pikafish exits the process if NNUE is absent when search starts. Guard strictly.
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL isDir = NO;
    BOOL exists = [fm fileExistsAtPath:nnuePath isDirectory:&isDir];
    unsigned long long size = exists && !isDir
        ? [[fm attributesOfItemAtPath:nnuePath error:nil] fileSize] : 0;
    if (!exists || size < 1000000) {
        if (error) {
            *error = [NSError errorWithDomain:@"XiangqiAI.Pikafish"
                                          code:1001
                                      userInfo:@{
                NSLocalizedDescriptionKey:
                    @"未找到有效的 pikafish.nnue 权重文件（约 50MB）。请先在 Mac 上运行 Scripts/setup.sh。"
            }];
        }
        return nil;
    }

    _core = std::make_unique<XiangqiEngine::EngineCore>();
    _queue = dispatch_queue_create("com.xiangqiai.pikafish", DISPATCH_QUEUE_SERIAL);
    _latestGeneration.store(0);

    std::string cppError;
    if (!_core->configure(toSTDString(nnuePath), static_cast<int>(threads),
                          static_cast<int>(hashMB), cppError)) {
        if (error) {
            *error = [NSError errorWithDomain:@"XiangqiAI.Pikafish"
                                          code:1002
                                      userInfo:@{NSLocalizedDescriptionKey: toNSString(cppError)}];
        }
        return nil;
    }
    return self;
}

- (void)analyzeFEN:(NSString *)fen
       movetimeMs:(NSInteger)movetimeMs
          multiPV:(NSInteger)multiPV
       generation:(NSInteger)generation
       completion:(PKAnalysisCompletion)completion {
    if (!_core) return;
    unsigned long long gen = static_cast<unsigned long long>(generation);
    _latestGeneration.store(gen);
    PKAnalysisCompletion handler = [completion copy];
    std::string fenStr = toSTDString(fen);

    dispatch_async(_queue, ^{
        if (_latestGeneration.load() != gen) {
            dispatch_async(dispatch_get_main_queue(), ^{
                handler(@[], @"", static_cast<NSInteger>(gen), nil);
            });
            return;
        }
        std::atomic<unsigned long long>* latestGen = &_latestGeneration;
        _core->analyze(fenStr, static_cast<int>(movetimeMs), static_cast<int>(multiPV), gen,
                       [latestGen, gen, handler](const XiangqiEngine::AnalysisResult& r) {
            // Called on our serial analysis queue, never on the search thread.
            if (r.generation != latestGen->load()) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    handler(@[], @"", static_cast<NSInteger>(gen), nil);
                });
                return;
            }

            NSMutableArray<PKCandidate *> *items = [NSMutableArray array];
            NSString *bm = toNSString(r.bestMove);
            for (const auto& line : r.lines) {
                PKCandidate *c = [[PKCandidate alloc] init];
                c.multiPV = line.multiPV;
                c.depth = line.depth;
                c.scoreCP = line.scoreCP;
                c.isMate = line.isMate;
                c.mateMoves = line.mateMoves;
                NSString *pv = toNSString(line.pv);
                c.pv = pv;
                NSArray<NSString *> *parts = [pv componentsSeparatedByCharactersInSet:
                                              NSCharacterSet.whitespaceCharacterSet];
                c.uciMove = parts.firstObject.length > 0 ? parts.firstObject : bm;
                [items addObject:c];
            }
            // Put the engine's actual bestmove first (it can differ from line 1 on time-out).
            [items sortUsingComparator:^NSComparisonResult(PKCandidate *a, PKCandidate *b) {
                BOOL am = [a.uciMove isEqualToString:bm];
                BOOL bM = [b.uciMove isEqualToString:bm];
                if (am != bM) return am ? NSOrderedAscending : NSOrderedDescending;
                return a.multiPV < b.multiPV ? NSOrderedAscending : NSOrderedDescending;
            }];

            dispatch_async(dispatch_get_main_queue(), ^{
                handler(items, bm, static_cast<NSInteger>(r.generation),
                        r.error.empty() ? nil : toNSString(r.error));
            });
        });
    });
}

- (void)cancel {
    _latestGeneration.fetch_add(1);
    if (_core) _core->cancel();
}

@end
