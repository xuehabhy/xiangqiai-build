#include "EngineCore.hpp"

#include <algorithm>
#include <chrono>
#include <sstream>
#include <utility>

#include "engine.h"
#include "misc.h"
#include "score.h"
#include "search.h"

namespace XiangqiEngine {

namespace {

void setOption(Stockfish::Engine& engine, const std::string& name, const std::string& value) {
    std::istringstream iss("name " + name + " value " + value);
    engine.get_options().setoption(iss);
}

bool isRedToMove(const std::string& fen) {
    std::istringstream iss(fen);
    std::string placement, side;
    iss >> placement >> side;
    return side != "b";
}

}  // namespace

struct EngineCore::Impl {
    std::unique_ptr<Stockfish::Engine> engine;

    // callMutex serializes analyze()/configure() calls on the API side.
    std::mutex callMutex;
    // mu protects state below, shared with engine search callbacks.
    std::mutex mu;
    std::condition_variable cv;

    bool inFlight = false;
    bool done = false;
    bool redToMove = true;
    int multiPV = 1;
    int configuredThreads = 0;
    int configuredHash = 0;
    std::string bestMove;
    std::map<int, LineInfo> lines;
    Completion completion;
    unsigned long long generation = 0;

    void bindCallbacks() {
        // Pikafish/Stockfish expects every callback slot to be non-empty.
        engine->set_on_verify_network([](std::string_view) {});
        engine->set_on_start([]() {});
        engine->set_on_update_no_moves([](const Stockfish::Engine::InfoShort&) {});
        engine->set_on_iter([](const Stockfish::Engine::InfoIter&) {});

        engine->set_on_update_full([this](const Stockfish::Engine::InfoFull& info) {
            std::lock_guard<std::mutex> lock(mu);
            if (!inFlight) return;

            LineInfo line;
            line.multiPV = static_cast<int>(info.multiPV);
            line.depth = info.depth;
            if (info.score.is<Stockfish::Score::InternalUnits>()) {
                long raw = static_cast<long>(
                    info.score.get<Stockfish::Score::InternalUnits>().value);
                line.scoreCP = redToMove ? raw : -raw;
            } else {
                line.isMate = true;
                long plies = static_cast<long>(
                    info.score.get<Stockfish::Score::Mate>().plies);
                long moves = (plies > 0 ? (plies + 1) : plies) / 2;
                line.mateMoves = redToMove ? moves : -moves;
            }
            line.pv = std::string(info.pv);
            lines[line.multiPV] = std::move(line);
        });

        engine->set_on_bestmove([this](std::string_view bm, std::string_view) {
            std::lock_guard<std::mutex> lock(mu);
            std::string b = std::string(bm);
            if ((b.empty() || b == "(none)" || b == "0000") && !lines.empty()) {
                std::istringstream pvStream(lines.begin()->second.pv);
                pvStream >> b;
            }
            bestMove = b;
            inFlight = false;
            done = true;
            cv.notify_all();
        });
    }
};

EngineCore::EngineCore() : impl_(std::make_unique<Impl>()) {
    impl_->engine = std::make_unique<Stockfish::Engine>(std::nullopt);
    impl_->bindCallbacks();
}

EngineCore::~EngineCore() {
    if (impl_ && impl_->engine) {
        impl_->engine->stop();
        impl_->engine->wait_for_search_finished();
    }
}

bool EngineCore::configure(const std::string& nnuePath,
                           int threads,
                           int hashMB,
                           std::string& error) {
    std::lock_guard<std::mutex> opLock(impl_->callMutex);
    impl_->engine->stop();
    impl_->engine->wait_for_search_finished();

    threads = std::max(1, std::min(threads, 4));  // mobile CPU / battery sweet spot
    hashMB = std::max(16, std::min(hashMB, 512));

    if (impl_->configuredThreads != threads) {
        setOption(*impl_->engine, "Threads", std::to_string(threads));
        impl_->configuredThreads = threads;
    }
    if (impl_->configuredHash != hashMB) {
        setOption(*impl_->engine, "Hash", std::to_string(hashMB));
        impl_->configuredHash = hashMB;
    }

    // Use full path so Pikafish's external NNUE loader finds the bundled file.
    setOption(*impl_->engine, "EvalFile", nnuePath);
    return true;
}

void EngineCore::analyze(const std::string& fen,
                         int movetimeMs,
                         int multiPV,
                         unsigned long long generation,
                         Completion completion) {
    std::unique_lock<std::mutex> opLock(impl_->callMutex);

    impl_->engine->stop();
    impl_->engine->wait_for_search_finished();

    movetimeMs = std::max(50, std::min(movetimeMs, 15000));
    multiPV = std::max(1, std::min(multiPV, 5));

    bool multiPVChanged = false;
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        multiPVChanged = (impl_->multiPV != multiPV);
        impl_->multiPV = multiPV;
    }
    if (multiPVChanged) {
        setOption(*impl_->engine, "MultiPV", std::to_string(multiPV));
    }

    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        impl_->generation = generation;
        impl_->completion = completion;
        impl_->bestMove.clear();
        impl_->lines.clear();
        impl_->done = false;
        impl_->redToMove = isRedToMove(fen);
        impl_->inFlight = true;
    }

    auto posError = impl_->engine->set_position(fen, {});
    if (posError.has_value()) {
        AnalysisResult result;
        result.generation = generation;
        result.fen = fen;
        result.error = posError->what();
        {
            std::lock_guard<std::mutex> lock(impl_->mu);
            impl_->inFlight = false;
            impl_->done = true;
            impl_->completion = nullptr;
        }
        opLock.unlock();
        if (completion) completion(result);
        return;
    }

    Stockfish::Search::LimitsType limits;
    limits.startTime = Stockfish::now();
    limits.movetime = movetimeMs;
    impl_->engine->go(limits);

    bool finished = false;
    {
        std::unique_lock<std::mutex> lock(impl_->mu);
        finished = impl_->cv.wait_for(
            lock, std::chrono::milliseconds(movetimeMs + 4000),
            [this] { return impl_->done; });
    }

    if (!finished) {
        impl_->engine->stop();
        impl_->engine->wait_for_search_finished();
    }

    AnalysisResult result;
    result.generation = generation;
    result.fen = fen;
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        result.bestMove = impl_->bestMove;
        for (const auto& kv : impl_->lines) {
            result.lines.push_back(kv.second);
        }
        impl_->inFlight = false;
        impl_->done = true;
        impl_->completion = nullptr;
    }
    opLock.unlock();
    if (completion) completion(result);
}

void EngineCore::cancel() {
    // stop() only flips an atomic flag inside Pikafish and is thread-safe.
    impl_->engine->stop();
}

}  // namespace XiangqiEngine
