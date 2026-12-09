import XCTest

/// Taps every mode in the running app on the simulator, checks the summary the app shows
/// (including whether the UI heartbeat kept ticking) and saves a screenshot per mode.
final class TaskRunnerUITests: XCTestCase {

    private let app = XCUIApplication()
    private var outDir: URL? {
        ProcessInfo.processInfo.environment["SCREENSHOT_DIR"].map { URL(fileURLWithPath: $0) }
    }

    override func setUp() { continueAfterFailure = false }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = outDir { try? s.pngRepresentation.write(to: dir.appendingPathComponent("\(name).png")) }
    }

    /// Parses "[total=… ticks=… expected=… responsive=… threads=… cancelled=… failed=…]".
    private func values(_ summary: String) -> [String: String] {
        guard let open = summary.lastIndex(of: "["), let close = summary.lastIndex(of: "]") else { return [:] }
        var out: [String: String] = [:]
        for pair in summary[summary.index(after: open)..<close].split(separator: " ") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { out[String(kv[0])] = String(kv[1]) }
        }
        return out
    }

    private func run(_ mode: String, index: Int) -> [String: String] {
        let button = app.buttons[mode]
        if !button.isHittable { app.scrollViews["scroll"].swipeDown() }
        button.tap()
        let summary = app.staticTexts["summary"]
        let done = NSPredicate(format: "label CONTAINS %@", "Done: \(mode)")
        expectation(for: done, evaluatedWith: summary)
        waitForExpectations(timeout: 20)
        app.scrollViews["scroll"].swipeUp()
        sleep(1)
        shot(String(format: "%02d_%@", index, mode.lowercased()))
        app.scrollViews["scroll"].swipeDown()
        app.scrollViews["scroll"].swipeDown()
        return values(summary.label)
    }

    func testAllModesInTheApp() {
        app.launch()
        XCTAssertTrue(app.buttons["SYNC_MAIN"].waitForExistence(timeout: 15))
        sleep(1)

        let syncMain = run("SYNC_MAIN", index: 1)
        XCTAssertEqual(syncMain["responsive"], "false", "blocking the main thread freezes the UI")
        XCTAssertGreaterThanOrEqual(Int(syncMain["total"] ?? "0") ?? 0, 3600)

        let syncBg = run("SYNC_BACKGROUND", index: 2)
        XCTAssertEqual(syncBg["responsive"], "true")
        XCTAssertGreaterThanOrEqual(Int(syncBg["total"] ?? "0") ?? 0, 3600)

        let threads = run("ASYNC_THREADS", index: 3)
        XCTAssertLessThan(Int(threads["total"] ?? "9999") ?? 9999, 2700)
        XCTAssertGreaterThan(Int(threads["threads"] ?? "0") ?? 0, 1)

        let asyncAwait = run("ASYNC_AWAIT", index: 4)
        XCTAssertLessThan(Int(asyncAwait["total"] ?? "9999") ?? 9999, 2700)
        XCTAssertEqual(asyncAwait["threads"], "1", "all on the main thread")
        XCTAssertEqual(asyncAwait["responsive"], "true", "non-blocking: UI stays responsive on main")

        let deps = run("DEPENDENCIES", index: 5)
        XCTAssertGreaterThanOrEqual(Int(deps["total"] ?? "0") ?? 0, 1900)

        let timeout = run("TIMEOUT", index: 6)
        XCTAssertEqual(timeout["cancelled"], "2")

        let failure = run("FAILURE", index: 7)
        XCTAssertEqual(failure["failed"], "1")
        XCTAssertEqual(failure["cancelled"], "3")

        _ = run("RACE", index: 8)
        XCTAssertTrue(app.staticTexts["summary"].label.contains("| synchronized = 200000"))
    }
}
