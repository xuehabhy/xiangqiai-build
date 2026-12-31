#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface PKCandidate : NSObject
@property (nonatomic, assign) NSInteger multiPV;
@property (nonatomic, assign) NSInteger depth;
@property (nonatomic, assign) NSInteger scoreCP;     // Red's perspective
@property (nonatomic, assign) BOOL isMate;
@property (nonatomic, assign) NSInteger mateMoves;   // Red's perspective, signed
@property (nonatomic, copy) NSString *pv;
@property (nonatomic, copy) NSString *uciMove;       // first move in PV
@end

typedef void (^PKAnalysisCompletion)(NSArray<PKCandidate *> *candidates,
                                     NSString *bestMove,
                                     NSInteger generation,
                                     NSString *_Nullable errorMessage);

@interface PikafishBridge : NSObject

- (nullable instancetype)initWithNNUEPath:(NSString *)nnuePath
                                 threads:(NSInteger)threads
                                  hashMB:(NSInteger)hashMB
                                   error:(NSError *_Nullable *_Nullable)error;

- (void)analyzeFEN:(NSString *)fen
       movetimeMs:(NSInteger)movetimeMs
          multiPV:(NSInteger)multiPV
       generation:(NSInteger)generation
       completion:(PKAnalysisCompletion)completion;

- (void)cancel;

@end

NS_ASSUME_NONNULL_END
