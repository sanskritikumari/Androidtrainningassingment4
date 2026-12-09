# Sync vs Async Task Runner (Android + iOS)

A program that runs the **same multiple tasks** in **synchronous** and **asynchronous** ways and
**measures** the difference: total time, which threads were used, and whether the UI stayed
responsive.

📄 **Report with the measured results:** [REPORT.md](REPORT.md)

| # | Mode | Android (Kotlin) | iOS (Swift) |
|---|---|---|---|
| 1 | Synchronous on the main thread (UI freezes) | blocking loop in the click handler | blocking loop in the button action |
| 2 | Synchronous on a background thread | `withContext(Dispatchers.IO)` | serial `DispatchQueue` |
| 3 | Asynchronous, parallel threads | `async(Dispatchers.IO)` + `awaitAll` | `DispatchGroup` + concurrent queue |
| 4 | Asynchronous, non-blocking on one thread | `async` + `delay` on Main | `TaskGroup` + `Task.sleep` on `@MainActor` |
| 5 | Tasks with dependencies | `async` / `await` graph | `async let` chains |
| 6 | Timeout | `withTimeoutOrNull` | throwing `TaskGroup` racing a timer |
| 7 | One task fails | `coroutineScope` cancels siblings | throwing `TaskGroup` cancels siblings |
| 8 | Shared counter: race vs synchronized | `synchronized(lock)` (start gate, 4 × 200,000) | `actor` (4 × 50,000) |

Tasks: **Download image** 1.2 s, **Fetch profile JSON** 0.8 s, **Query database** 1.0 s,
**Compress logs** 0.6 s (sum 3.6 s, longest 1.2 s). Mode 5 adds Resize (needs Download), Parse
(needs Fetch) and Build (needs all).

The app shows a **UI heartbeat** that the main thread updates every 100 ms (it stops when the
UI is frozen), a **timeline (Gantt) chart** of every run, and the numbers.

## Run it
**Android:** open `android/` in Android Studio, or use `./gradlew testDebugUnitTest` (engine tests)
and `./gradlew connectedDebugAndroidTest` (UI test, needs an emulator).
**iOS (Mac + Xcode 15+):** `brew install xcodegen && cd ios && xcodegen generate && open TaskRunner.xcodeproj`, then run, or press ⌘U.

Every push runs all tests on an Android emulator and an iPhone simulator in GitHub Actions.
Measurements and screenshots are published to the [`results` branch](../../tree/results).

## Screenshots: timelines from the CI runs

**Android emulator**

| 1. Sync on main (UI frozen) | 3. Parallel threads | 4. Coroutines, one thread | 5. Dependencies |
|---|---|---|---|
| ![](docs/screenshots/android/01_sync_main.png) | ![](docs/screenshots/android/03_async_threads.png) | ![](docs/screenshots/android/04_async_coroutines.png) | ![](docs/screenshots/android/05_dependencies.png) |
| **6. Timeout** | **7. Failure** | **8. Race vs lock** | **2. Sync on background** |
| ![](docs/screenshots/android/06_timeout.png) | ![](docs/screenshots/android/07_failure.png) | ![](docs/screenshots/android/08_race.png) | ![](docs/screenshots/android/02_sync_background.png) |

**iPhone simulator**

| 1. Sync on main | 4. async/await on MainActor | 5. Dependencies | 8. Race vs actor |
|---|---|---|---|
| ![](docs/screenshots/ios/01_sync_main.png) | ![](docs/screenshots/ios/04_async_await.png) | ![](docs/screenshots/ios/05_dependencies.png) | ![](docs/screenshots/ios/08_race.png) |
