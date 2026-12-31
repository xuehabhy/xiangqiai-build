#pragma once

#include <condition_variable>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace Stockfish {
class Engine;
}

namespace XiangqiEngine {

struct LineInfo {
    int multiPV = 1;
    int depth = 0;
    // All scores are from Red's perspective (positive = Red better).
    long scoreCP = 0;
    bool isMate = false;
    // Positive: Red mates in N moves. Negative: Red gets mated in N moves.
    long mateMoves = 0;
    std::string pv;
};

struct AnalysisResult {
    unsigned long long generation = 0;
    std::string fen;
    std::string bestMove;
    std::vector<LineInfo> lines;
    std::string error;
};

// Thin, UI-agnostic wrapper around Stockfish::Engine (Pikafish).
// This file is pure C++ so it can be unit-tested off-device as well.
class EngineCore {
public:
    using Completion = std::function<void(const AnalysisResult&)>;

    EngineCore();
    ~EngineCore();

    EngineCore(const EngineCore&) = delete;
    EngineCore& operator=(const EngineCore&) = delete;

    bool configure(const std::string& nnuePath,
                   int threads,
                   int hashMB,
                   std::string& error);

    // Blocks until this search finishes (or times out / errors). Call on a serial queue.
    void analyze(const std::string& fen,
                 int movetimeMs,
                 int multiPV,
                 unsigned long long generation,
                 Completion completion);

    // Thread-safe: interrupts an in-flight search; on_bestmove will release analyze().
    void cancel();

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace XiangqiEngine
