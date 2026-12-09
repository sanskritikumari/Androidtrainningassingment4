import XCTest
@testable import TaskRunner

/// Unit tests for the engine's timing rules, with real threads and real time (hosted in the app).
/// Each test appends its measurements to $SCREENSHOT_DIR/task-results-ios.txt for the report.
final class TaskEngineTests: XCTestCase {

    private let engine = TaskEngine()
    private let sum = TaskEngine.sumMs
    private let maxMs = TaskEngine.maxMs

    private func save(_ r: RunResult) {
        var text = "MODE \(r.mode.rawValue) | total=\(r.totalMs)ms | sum=\(r.sumOfDurationsMs)ms | " +
                   "speedup=\(String(format: "%.2f", r.speedup)) | \(r.note)\n"
        for t in r.records {
            text += "    \(t.id) \(t.name.padding(toLength: 34, withPad: " ", startingAt: 0)) " +
                    "\(String(format: "%5d", t.startMs)) → \(String(format: "%5d", t.endMs)) ms  " +
                    "\(t.status.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0)) thread=\(t.thread)\n"
        }
        guard let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"],
              let data = text.data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("task-results-ios.txt")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }

    private func record(_ r: RunResult, _ id: String) -> TaskRecord { r.records.first { $0.id == id }! }

    private func awaitCompletion(_ start: (@escaping (RunResult) -> Void) -> Void) async -> RunResult {
        await withCheckedContinuation { cont in start { cont.resume(returning: $0) } }
    }

    func test1_synchronous_takesTheSum_andRunsInOrder() {
        let r = engine.runSyncOnCurrentThread()
        save(r)
        XCTAssertGreaterThanOrEqual(r.totalMs, sum)
        for (a, b) in zip(r.records, r.records.dropFirst()) {
            XCTAssertGreaterThanOrEqual(b.startMs, a.endMs, "\(b.id) starts after \(a.id) ends")
        }
        XCTAssertEqual(Set(r.records.map(\.thread)), ["main"])
    }

    func test2_synchronousOnBackground_isSequential_offMain() async {
        let r = await awaitCompletion { self.engine.runSyncBackground(completion: $0) }
        save(r)
        XCTAssertGreaterThanOrEqual(r.totalMs, sum)
        XCTAssertFalse(r.records.contains { $0.thread == "main" })
        XCTAssertEqual(Set(r.records.map(\.thread)).count, 1, "one serial queue → one thread at a time")
    }

    func test3_asyncThreads_parallel_onSeveralThreads() async {
        let r = await awaitCompletion { self.engine.runAsyncThreads(completion: $0) }
        save(r)
        XCTAssertGreaterThanOrEqual(r.totalMs, maxMs)
        XCTAssertLessThan(r.totalMs, sum * 3 / 4)
        XCTAssertGreaterThan(Set(r.records.map(\.thread)).count, 1)
    }

    @MainActor
    func test4_asyncAwait_concurrent_onTheMainThreadOnly() async {
        let r = await engine.runAsyncAwait()
        save(r)
        XCTAssertGreaterThanOrEqual(r.totalMs, maxMs)
        XCTAssertLessThan(r.totalMs, sum * 3 / 4)
        XCTAssertEqual(Set(r.records.map(\.thread)), ["main"])
    }

    @MainActor
    func test5_dependencies_followTheGraph() async {
        let r = await engine.runDependencies()
        save(r)
        XCTAssertGreaterThanOrEqual(record(r, "T5").startMs, record(r, "T1").endMs)
        XCTAssertGreaterThanOrEqual(record(r, "T6").startMs, record(r, "T2").endMs)
        for id in ["T3", "T5", "T6"] { XCTAssertGreaterThanOrEqual(record(r, "T7").startMs, record(r, id).endMs) }
        XCTAssertGreaterThanOrEqual(r.totalMs, TaskEngine.criticalPathMs)
        XCTAssertLessThan(r.totalMs, r.sumOfDurationsMs * 3 / 4)
    }

    @MainActor
    func test6_timeout_cancelsUnfinishedTasks() async {
        let r = await engine.runTimeout()
        save(r)
        XCTAssertEqual(Set(r.records.filter { $0.status == .done }.map(\.id)), ["T2", "T4"])
        XCTAssertEqual(Set(r.records.filter { $0.status == .cancelled }.map(\.id)), ["T1", "T3"])
    }

    @MainActor
    func test7_failure_cancelsSiblings() async {
        let r = await engine.runFailure()
        save(r)
        XCTAssertEqual(record(r, "T3").status, .failed)
        for id in ["T1", "T2", "T4"] { XCTAssertEqual(record(r, id).status, .cancelled, id) }
        XCTAssertTrue(r.note.contains("failed"))
    }

    func test8_race_actorCounterIsExact() async {
        let r = await engine.runRace()
        save(r)
        let expected = TaskEngine.raceWorkers * TaskEngine.raceIncrements
        XCTAssertTrue(r.note.contains("| synchronized = \(expected)"), r.note)
    }
}
