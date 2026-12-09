import Foundation

/// One unit of simulated work (like a network call or a database query).
struct TaskSpec {
    let id: String
    let name: String
    let duration: TimeInterval            // seconds
    var failAfter: TimeInterval? = nil    // if set, the task throws after this time
}

enum TaskStatus: String { case done = "DONE", cancelled = "CANCELLED", failed = "FAILED" }

/// What actually happened to one task (times in ms since the run started).
struct TaskRecord {
    let id: String
    let name: String
    let startMs: Int
    let endMs: Int
    let thread: String
    let status: TaskStatus
}

enum RunMode: String, CaseIterable {
    case syncMain = "SYNC_MAIN"
    case syncBackground = "SYNC_BACKGROUND"
    case asyncThreads = "ASYNC_THREADS"
    case asyncAwait = "ASYNC_AWAIT"
    case dependencies = "DEPENDENCIES"
    case timeout = "TIMEOUT"
    case failure = "FAILURE"
    case race = "RACE"

    var title: String {
        switch self {
        case .syncMain: return "1. Synchronous on the MAIN thread"
        case .syncBackground: return "2. Synchronous on a background queue"
        case .asyncThreads: return "3. Async, parallel threads (GCD)"
        case .asyncAwait: return "4. Async/await, non-blocking"
        case .dependencies: return "5. Async with dependencies"
        case .timeout: return "6. Async with a 0.9 s timeout"
        case .failure: return "7. Async with a failing task"
        case .race: return "8. Shared counter: race vs actor"
        }
    }

    var explanation: String {
        switch self {
        case .syncMain: return "Tasks run one after another and block the main thread: the UI freezes until all finish."
        case .syncBackground: return "Still sequential (total = sum) but on a serial background queue, so the UI stays responsive."
        case .asyncThreads: return "DispatchGroup + concurrent queue: each blocking task gets its own thread, total ≈ the longest task."
        case .asyncAwait: return "TaskGroup + Task.sleep on the MainActor: tasks suspend instead of blocking, so all run concurrently on ONE thread."
        case .dependencies: return "async let chains: Resize waits for Download, Parse waits for Fetch, Build waits for all: total ≈ critical path."
        case .timeout: return "A timer task races the work in a throwing TaskGroup: after 0.9 s the unfinished tasks are CANCELLED."
        case .failure: return "Task 3 throws at 0.5 s: the throwing TaskGroup cancels its siblings and rethrows the error."
        case .race: return "4 threads increment one counter: without synchronization updates are lost; with an actor it is exact."
        }
    }
}

struct RunResult {
    let mode: RunMode
    let totalMs: Int
    let sumOfDurationsMs: Int
    let records: [TaskRecord]
    var note: String = ""
    var speedup: Double { totalMs == 0 ? 0 : Double(sumOfDurationsMs) / Double(totalMs) }
}

struct TaskFailure: LocalizedError {
    let name: String
    var errorDescription: String? { "\(name) failed" }
}
struct TimeoutError: Error {}

/// Thread-safe collector of task records.
final class Recorder: @unchecked Sendable {
    let t0 = Recorder.nowMs()
    private var items: [TaskRecord] = []
    private let lock = NSLock()

    static func nowMs() -> Int { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

    func add(_ spec: TaskSpec, start: Int, end: Int, thread: String, status: TaskStatus) {
        lock.lock(); defer { lock.unlock() }
        items.append(TaskRecord(id: spec.id, name: spec.name, startMs: start - t0, endMs: end - t0,
                                thread: thread, status: status))
    }

    var sorted: [TaskRecord] {
        lock.lock(); defer { lock.unlock() }
        return items.sorted { $0.startMs < $1.startMs }
    }

    var elapsed: Int { Recorder.nowMs() - t0 }
}

/// Name of the current thread, usable from async code too.
func currentThreadName() -> String {
    if pthread_main_np() != 0 { return "main" }
    return "thread-\(pthread_mach_thread_np(pthread_self()))"
}

/// Unprotected box for the race-condition demo (intentionally NOT thread-safe).
final class UnsafeCounter: @unchecked Sendable { var value = 0 }

/// The safe alternative: an actor serializes access to its state.
actor SafeCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

/// Runs the same tasks synchronously and asynchronously and measures what happens.
final class TaskEngine: @unchecked Sendable {

    static let tasks = [
        TaskSpec(id: "T1", name: "Download image", duration: 1.2),
        TaskSpec(id: "T2", name: "Fetch profile JSON", duration: 0.8),
        TaskSpec(id: "T3", name: "Query database", duration: 1.0),
        TaskSpec(id: "T4", name: "Compress logs", duration: 0.6)
    ]
    static let sumMs = 3600
    static let maxMs = 1200
    static let resize = TaskSpec(id: "T5", name: "Resize image (needs T1)", duration: 0.5)
    static let parse = TaskSpec(id: "T6", name: "Parse JSON (needs T2)", duration: 0.3)
    static let build = TaskSpec(id: "T7", name: "Build screen (needs T3,T5,T6)", duration: 0.2)
    static let criticalPathMs = 1200 + 500 + 200
    static let timeout: TimeInterval = 0.9
    static let raceWorkers = 4
    static let raceIncrements = 50_000

    // MARK: Work units

    /// BLOCKING work: occupies the current thread for the whole duration.
    private func blockingWork(_ spec: TaskSpec, _ rec: Recorder) {
        let start = Recorder.nowMs()
        Thread.sleep(forTimeInterval: spec.duration)
        rec.add(spec, start: start, end: Recorder.nowMs(), thread: currentThreadName(), status: .done)
    }

    /// NON-BLOCKING work: suspends, freeing the thread for other tasks meanwhile.
    /// @MainActor matters: a NON-isolated async function called from main-actor code runs on the
    /// cooperative thread pool (SE-0338), so without it the "one thread" demo would use several.
    @MainActor
    private func suspendingWork(_ spec: TaskSpec, _ rec: Recorder) async throws {
        let start = Recorder.nowMs()
        let thread = currentThreadName()
        do {
            if let failAfter = spec.failAfter {
                try await Task.sleep(nanoseconds: UInt64(failAfter * 1_000_000_000))
                rec.add(spec, start: start, end: Recorder.nowMs(), thread: thread, status: .failed)
                throw TaskFailure(name: spec.name)
            }
            try await Task.sleep(nanoseconds: UInt64(spec.duration * 1_000_000_000))
            rec.add(spec, start: start, end: Recorder.nowMs(), thread: thread, status: .done)
        } catch is CancellationError {
            rec.add(spec, start: start, end: Recorder.nowMs(), thread: thread, status: .cancelled)
            throw CancellationError()
        }
    }

    // MARK: 1. Synchronous

    /// Mode 1: blocks the CALLING thread. Called from a button handler, it freezes the UI.
    func runSyncOnCurrentThread() -> RunResult {
        let rec = Recorder()
        Self.tasks.forEach { blockingWork($0, rec) }
        return RunResult(mode: .syncMain, totalMs: rec.elapsed, sumOfDurationsMs: Self.sumMs, records: rec.sorted)
    }

    /// Mode 2: the same sequential code on a serial background queue (GCD).
    func runSyncBackground(completion: @escaping (RunResult) -> Void) {
        let queue = DispatchQueue(label: "serial.background")
        queue.async {
            let rec = Recorder()
            Self.tasks.forEach { self.blockingWork($0, rec) }
            let result = RunResult(mode: .syncBackground, totalMs: rec.elapsed, sumOfDurationsMs: Self.sumMs, records: rec.sorted)
            DispatchQueue.main.async { completion(result) }    // back to main for the UI
        }
    }

    // MARK: 2. Asynchronous

    /// Mode 3: blocking tasks in parallel on a concurrent queue, joined with a DispatchGroup.
    func runAsyncThreads(completion: @escaping (RunResult) -> Void) {
        let rec = Recorder()
        let group = DispatchGroup()
        for spec in Self.tasks {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { self.blockingWork(spec, rec) }
        }
        group.notify(queue: .main) {
            let threads = Set(rec.sorted.map(\.thread)).count
            completion(RunResult(mode: .asyncThreads, totalMs: rec.elapsed, sumOfDurationsMs: Self.sumMs,
                                 records: rec.sorted, note: "threads used: \(threads)"))
        }
    }

    /// Mode 4: non-blocking tasks, concurrently, all on the main thread.
    @MainActor
    func runAsyncAwait() async -> RunResult {
        let rec = Recorder()
        await withTaskGroup(of: Void.self) { group in
            for spec in Self.tasks {
                group.addTask { @MainActor in try? await self.suspendingWork(spec, rec) }
            }
        }
        let threads = Set(rec.sorted.map(\.thread)).count
        return RunResult(mode: .asyncAwait, totalMs: rec.elapsed, sumOfDurationsMs: Self.sumMs,
                         records: rec.sorted, note: "threads used: \(threads)")
    }

    /// Runs specs one after another (a dependency chain).
    @MainActor
    private func chain(_ specs: [TaskSpec], _ rec: Recorder) async {
        for spec in specs { try? await suspendingWork(spec, rec) }
    }

    /// Mode 5: a task graph with `async let`. Each chain waits only for what it needs.
    @MainActor
    func runDependencies() async -> RunResult {
        let rec = Recorder()
        async let image: Void = chain([Self.tasks[0], Self.resize], rec)      // T1 → T5
        async let profile: Void = chain([Self.tasks[1], Self.parse], rec)     // T2 → T6
        async let database: Void = chain([Self.tasks[2]], rec)                // T3
        async let compress: Void = chain([Self.tasks[3]], rec)                // T4
        _ = await (image, profile, database, compress)
        try? await suspendingWork(Self.build, rec)                           // T7 needs all
        let sum = Self.sumMs + 500 + 300 + 200
        return RunResult(mode: .dependencies, totalMs: rec.elapsed, sumOfDurationsMs: sum, records: rec.sorted,
                         note: "critical path T1→T5→T7 = \(Self.criticalPathMs) ms")
    }

    /// Mode 6: a timer child races the work; the first error cancels the whole group.
    @MainActor
    func runTimeout() async -> RunResult {
        let rec = Recorder()
        var timedOut = false
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for spec in Self.tasks {
                    group.addTask { @MainActor in try await self.suspendingWork(spec, rec) }
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(Self.timeout * 1_000_000_000))
                    throw TimeoutError()
                }
                // Wait for the 4 work tasks; the timer may throw first.
                for _ in 0..<Self.tasks.count { try await group.next() }
                group.cancelAll()                                   // all done in time: stop the timer
            }
        } catch is TimeoutError {
            timedOut = true
        } catch {}
        let done = rec.sorted.filter { $0.status == .done }.count
        return RunResult(mode: .timeout, totalMs: rec.elapsed, sumOfDurationsMs: Self.sumMs, records: rec.sorted,
                         note: timedOut ? "timed out after \(Int(Self.timeout * 1000)) ms: \(done) of \(Self.tasks.count) tasks finished" : "all finished")
    }

    /// Mode 7: one child throws, so the throwing TaskGroup cancels the others and rethrows.
    @MainActor
    func runFailure() async -> RunResult {
        let rec = Recorder()
        let specs = Self.tasks.map { spec -> TaskSpec in
            var s = spec
            if s.id == "T3" { s.failAfter = 0.5 }
            return s
        }
        var message = "none"
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for spec in specs { group.addTask { @MainActor in try await self.suspendingWork(spec, rec) } }
                // NOT group.waitForAll(): it waits for EVERY child and only then rethrows, without
                // cancelling the siblings. Iterating rethrows at the FIRST failure; leaving the body
                // with an error makes the group cancel (and await) the remaining children.
                for try await _ in group {}
            }
        } catch {
            message = error.localizedDescription
        }
        let cancelled = rec.sorted.filter { $0.status == .cancelled }.count
        return RunResult(mode: .failure, totalMs: rec.elapsed, sumOfDurationsMs: Self.sumMs, records: rec.sorted,
                         note: "caught: \(message); siblings cancelled: \(cancelled)")
    }

    /// Mode 8: the same increment loop without and with synchronization.
    func runRace() async -> RunResult {
        let rec = Recorder()
        let expected = Self.raceWorkers * Self.raceIncrements

        let unsafe = UnsafeCounter()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                DispatchQueue.concurrentPerform(iterations: Self.raceWorkers) { w in
                    let start = Recorder.nowMs()
                    for _ in 0..<Self.raceIncrements { unsafe.value += 1 }   // read-modify-write: NOT atomic
                    rec.add(TaskSpec(id: "U\(w + 1)", name: "Unsynchronized worker \(w + 1)", duration: 0),
                            start: start, end: Recorder.nowMs(), thread: currentThreadName(), status: .done)
                }
                done.resume()
            }
        }

        let safe = SafeCounter()
        await withTaskGroup(of: Void.self) { group in
            for w in 1...Self.raceWorkers {
                group.addTask {
                    let start = Recorder.nowMs()
                    let thread = currentThreadName()
                    for _ in 0..<Self.raceIncrements { await safe.increment() }
                    rec.add(TaskSpec(id: "S\(w)", name: "Synchronized worker \(w) (actor)", duration: 0),
                            start: start, end: Recorder.nowMs(), thread: thread, status: .done)
                }
            }
        }
        let safeValue = await safe.value
        return RunResult(mode: .race, totalMs: rec.elapsed, sumOfDurationsMs: 0, records: rec.sorted,
                         note: "expected \(expected) | unsynchronized = \(unsafe.value) (lost \(expected - unsafe.value)) | synchronized = \(safeValue)")
    }

    /// Runs any mode and calls back on the main thread (used by the UI).
    @MainActor
    func run(_ mode: RunMode, completion: @escaping (RunResult) -> Void) {
        switch mode {
        case .syncMain: completion(runSyncOnCurrentThread())
        case .syncBackground: runSyncBackground(completion: completion)
        case .asyncThreads: runAsyncThreads(completion: completion)
        case .asyncAwait: Task { @MainActor in completion(await runAsyncAwait()) }
        case .dependencies: Task { @MainActor in completion(await runDependencies()) }
        case .timeout: Task { @MainActor in completion(await runTimeout()) }
        case .failure: Task { @MainActor in completion(await runFailure()) }
        case .race: Task { @MainActor in completion(await runRace()) }
        }
    }
}
