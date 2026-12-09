# Project Report: Synchronous and Asynchronous Operations on Multiple Tasks

**Assignment:** Create a program of synchronous and asynchronous operations on operating multiple tasks.
**Platforms:** Android (Kotlin, coroutines) and iOS (Swift, GCD + async/await)
**Repository:** https://github.com/sanskritikumari/Androidtrainningassingment4
**Date:** December 2026

---

## 1. Abstract

The program runs the **same four tasks** in eight different ways, from fully synchronous on the
main thread to structured asynchronous code with dependencies, timeouts, failures and shared
state. For every run it **measures** the total time, the start and end of each task, the thread
each task ran on, and whether the UI stayed responsive. A "heartbeat" counter that only the main
thread can update shows responsiveness. Both apps were run on a real Android emulator and an
iPhone simulator in GitHub Actions, and every number below comes from those runs
(`docs/task-results-android.txt`, `docs/task-results-ios.txt`).

## 2. Key concepts

| Term | Meaning |
|---|---|
| **Synchronous** | The caller waits until the operation finishes. Tasks run one after another; total time = sum. |
| **Asynchronous** | The caller starts the operation and continues; the result arrives later. Tasks can overlap; total time ≈ the longest chain. |
| **Blocking** | Work that occupies its thread the whole time (`Thread.sleep`, CPU work, blocking I/O). |
| **Non-blocking / suspending** | Work that releases its thread while waiting (`delay`, `Task.sleep`, async I/O), so one thread can serve many tasks. |
| **Concurrency vs parallelism** | Concurrency means tasks are *in progress* at the same time (possibly on one thread). Parallelism means they *execute* at the same instant on different threads or cores. |
| **Main (UI) thread** | Draws the UI and handles touches. Blocking it freezes the app (on Android, about 5 s triggers "App Not Responding"). |
| **Structured concurrency** | Child tasks live inside a scope (`coroutineScope`, `TaskGroup`). The scope waits for them, cancels them on failure or timeout, and propagates errors. |
| **Race condition / synchronization** | Unprotected concurrent read-modify-write loses updates. A lock, `Mutex` or `actor` makes access one at a time. |

## 3. The tasks

| Id | Task | Duration |
|---|---|---|
| T1 | Download image | 1.2 s |
| T2 | Fetch profile JSON | 0.8 s |
| T3 | Query database | 1.0 s |
| T4 | Compress logs | 0.6 s |
| | **Sum** / **longest** | **3.6 s** / **1.2 s** |
| T5 | Resize image (needs T1) | 0.5 s (mode 5) |
| T6 | Parse JSON (needs T2) | 0.3 s (mode 5) |
| T7 | Build screen (needs T3, T5, T6) | 0.2 s (mode 5) |

## 4. The eight modes and how each is implemented

| # | Mode | Android (Kotlin) | iOS (Swift) |
|---|---|---|---|
| 1 | **Synchronous, main thread** | `forEach { Thread.sleep }` inside the click handler | `forEach { Thread.sleep }` inside the button action |
| 2 | **Synchronous, background thread** | `withContext(Dispatchers.IO) { forEach { … } }` | serial `DispatchQueue.async`, then `DispatchQueue.main.async` for the UI |
| 3 | **Async, parallel threads** | `map { async(Dispatchers.IO) { blocking } }.awaitAll()` | `DispatchQueue.global().async(group:)` + `group.notify(queue: .main)` |
| 4 | **Async, non-blocking, one thread** | `map { async { delay(…) } }.awaitAll()` on Main | `withTaskGroup` + `@MainActor` children using `Task.sleep` |
| 5 | **Dependencies** | `async` deferreds; children `await()` what they need | `async let` chains (T1→T5, T2→T6), then T7 |
| 6 | **Timeout (0.9 s)** | `withTimeoutOrNull(900) { … }` | throwing `TaskGroup` with a timer child that throws |
| 7 | **One task fails** | `coroutineScope { … }` cancels siblings, rethrows | throwing `TaskGroup`, iterated with `for try await` |
| 8 | **Shared counter** | 4 workers on `Dispatchers.Default` with a start gate: plain `counter++` vs `synchronized(lock)` | `concurrentPerform` with plain `+= 1` vs an `actor` counter |

Code: `android/app/src/main/java/com/example/taskrunner/TaskEngine.kt` and
`ios/TaskRunner/TaskEngine.swift`. Each mode is one commented function.

## 5. Measured results

### 5.1 Android: in the app on an Android 10 emulator (`TaskRunnerUiTest`)

| # | Mode | Total | Speed-up vs sum | Threads | UI heartbeat (got / expected) | UI |
|---|---|---|---|---|---|---|
| 1 | Sync, main thread | **3,603 ms** | ×1.00 | main | **0 / 36** | ❌ **frozen** |
| 2 | Sync, background | 3,603 ms | ×1.00 | 1 worker | 36 / 36 | ✅ responsive |
| 3 | Async, parallel threads | **1,204 ms** | **×2.99** | 4 workers | 12 / 12 | ✅ |
| 4 | Async, coroutines | **1,211 ms** | **×2.97** | **1 (main)** | 12 / 12 | ✅ |
| 5 | Dependencies | 1,901 ms (critical path 1,900) | ×2.42 of 4,600 | main | 18 / 19 | ✅ |
| 6 | Timeout 0.9 s | 902 ms | n/a | main | 9 / 9 | ✅ T2, T4 done; T1, T3 **cancelled** |
| 7 | One task fails | 501 ms | n/a | main | 5 / 5 | ✅ T3 **failed**, 3 siblings **cancelled** |
| 8 | Shared counter | 51 ms | n/a | 4 workers | — | unsynchronized **266,072** / 800,000 (**lost 533,928**); synchronized **800,000** |

### 5.2 iOS: engine on an iPhone simulator (`TaskEngineTests`)

| # | Mode | Total | Speed-up | Threads | Result |
|---|---|---|---|---|---|
| 1 | Sync, main thread | 3,606 ms | ×1.00 | main | sequential |
| 2 | Sync, background queue | 3,618 ms | ×1.00 | 1 GCD thread | sequential, off main |
| 3 | Async, GCD threads | **1,211 ms** | **×2.97** | 4 | parallel |
| 4 | Async/await, MainActor | **1,245 ms** | **×2.89** | **1 (main)** | concurrent on one thread |
| 5 | Dependencies (`async let`) | 1,926 ms (critical path 1,900) | ×2.39 of 4,600 | main | graph respected |
| 6 | Timeout 0.9 s | 953 ms | n/a | main | 2 done, 2 cancelled |
| 7 | One task fails | 526 ms | n/a | main | 1 failed, 3 cancelled |
| 8 | Shared counter | 348 ms | n/a | 4 + pool | unsynchronized **155,668** / 200,000 (**lost 44,332**); actor **200,000** |

The iOS **UI test** ran the same eight modes in the app. It showed the same pattern, including
`responsive=false` with 0 / 36 heartbeat ticks for mode 1 and `responsive=true` for every other
mode. See the screenshots in `docs/screenshots/ios/`.

### 5.3 What the timelines show

Every run draws a Gantt chart (screenshots in `docs/screenshots/`):

- **Modes 1–2:** a staircase. Each bar starts where the previous one ended (T2 1201→2001,
  T3 2001→3002 …).
- **Modes 3–4:** four bars starting at the same time; the run ends with the longest one (T1).
- **Mode 5:** T1–T4 start together, T6 starts at 802 ms (when T2 ended), T5 at 1203 ms (when T1
  ended), and T7 at 1706 ms, once T3, T5 and T6 were all done.
- **Modes 6–7:** grey (cancelled) bars all end at the same instant, the timeout (≈ 900 ms) or the
  failure (≈ 500 ms). The failed task is red.

## 6. Analysis

1. **Synchronous = sum, asynchronous ≈ longest.** Running the four tasks concurrently cut the
   total from 3.6 s to 1.2 s (×3.0) on both platforms. With dependencies, the total equals the
   **critical path** (T1 → T5 → T7 = 1.9 s), not the sum of 4.6 s.
2. **Where work runs matters as much as how.** Modes 1 and 2 run the same code with the same
   3.6 s total, but mode 1 froze the UI (0 of 36 heartbeat ticks) and mode 2 didn't (36 / 36).
   Blocking work must never run on the main thread.
3. **Asynchronous doesn't require more threads.** Modes 4–7 ran every task on the **main
   thread** and still overlapped them with a responsive UI, because `delay` / `Task.sleep`
   *suspend* instead of blocking. Mode 3 needed 4 threads for the same speed-up, because its work
   blocks.
4. **Structured concurrency handles the hard cases automatically.** The timeout cancelled exactly
   the two tasks longer than 0.9 s. One failure cancelled all three siblings within about 1 ms,
   and the error was caught in one place, with no leaked tasks.
5. **Shared mutable state needs synchronization.** Without it, concurrent `counter++` lost
   **67 %** of the updates on Android and **22 %** on iOS. With a lock or an actor the result was
   exact. The amount lost varies from run to run (an earlier Android run, before the start gate,
   lost none because the workers barely overlapped). That unpredictability is exactly what makes
   race conditions dangerous.

## 7. Pitfalls found while running it (and fixed)

| Pitfall | What happened | Fix |
|---|---|---|
| **Coroutine debug thread names** (Android) | In JVM tests, kotlinx.coroutines debug mode renamed the thread to `Test worker @coroutine#2`, `#3` …, so 4 coroutines on one thread looked like 4 threads. | Compare `name.substringBefore(" @coroutine")`. |
| **Non-isolated async functions leave the main actor** (iOS) | The "one-thread" demo first reported 3 threads. A non-isolated `async` function called from `@MainActor` code runs on the cooperative thread pool (Swift 5.7+, SE-0338). | Mark the work function `@MainActor`. |
| **`TaskGroup.waitForAll()` doesn't cancel on error** (iOS) | When T3 failed, the siblings were not cancelled: `waitForAll()` waits for *every* child and only then rethrows. | Iterate with `for try await _ in group`. The first error exits the body, and the group cancels the rest. (Kotlin's `awaitAll` in `coroutineScope` already behaves this way.) |
| **A race that doesn't show** | With staggered starts and short loops, the unsynchronized counter sometimes lost nothing. | A start gate (`CompletableDeferred`) releases all workers together, plus more iterations. |
| **Timeout equal to a task's duration** | A 1.0 s timeout against a 1.0 s task is a coin flip. | Timeout set to 0.9 s, which leaves a 100 ms margin on both sides. |
| **`Mutex` is slow under contention** | The coroutine `Mutex` took 5.2 s for 200,000 increments. | `synchronized(lock)` (a JVM monitor) for the hot loop: 800,000 increments in milliseconds. `Mutex` remains right when the critical section must *suspend*. |

## 8. Choosing the right tool

| Situation | Android | iOS |
|---|---|---|
| UI update after background work | `withContext(Dispatchers.Main)` / `lifecycleScope` | `@MainActor` / `DispatchQueue.main.async` |
| Blocking I/O or legacy blocking APIs | `Dispatchers.IO` | background `DispatchQueue` |
| CPU-heavy work | `Dispatchers.Default` | `Task.detached` / global queue |
| Many independent async calls | `async` + `awaitAll` | `async let` / `TaskGroup` |
| Must finish within a time limit | `withTimeout(OrNull)` | `TaskGroup` racing a timer |
| All-or-nothing group | `coroutineScope` | `withThrowingTaskGroup` + `for try await` |
| Keep going if one fails | `supervisorScope` | non-throwing `TaskGroup`, collect `Result`s |
| Shared mutable state | `Mutex`, `synchronized`, atomics | `actor`, `NSLock`, serial queue |

## 9. Testing

| Platform | Tests | Result |
|---|---|---|
| Android, JVM | `TaskEngineTest`: 8 tests (ordering, total time, thread count, dependency graph, timeout, failure, race) | ✅ 8 / 8 passed |
| Android, emulator | `TaskRunnerUiTest`: taps all 8 modes in the app, checks timings, threads, cancellations, heartbeat, race | ✅ passed |
| iOS, simulator | `TaskEngineTests`: 8 tests | ✅ 8 / 8 passed |
| iOS, simulator | `TaskRunnerUITests`: taps all 8 modes, reads the app's summary, checks responsiveness and counts | ✅ passed |

Every push runs all of them in GitHub Actions and publishes the measurements and screenshots to
the [`results` branch](../../tree/results). The APK is attached to the `latest` release.

## 10. Conclusion

Measured on real devices, asynchronous execution ran the same work about **3× faster** than
synchronous execution. With dependencies it reached the theoretical minimum, the critical path.
The tests also showed:
- **Where** blocking work runs decides whether the app freezes.
- **Non-blocking** async code achieves concurrency even on a single thread.
- **Structured concurrency** cleanly handles timeouts and failures by cancelling what is no longer
  needed.
- **Shared state** must be synchronized, or updates are silently lost.
