import UIKit

/// One screen: a HEARTBEAT that ticks every 100 ms on the main thread (it stops when the main
/// thread is blocked), a button per mode, a Gantt chart of the last run and its numbers.
final class MainViewController: UIViewController {

    private let engine = TaskEngine()
    private var heartbeat = 0
    private var heartbeatTimer: Timer?
    private let heartbeatLabel = UILabel()
    private let explanationLabel = UILabel()
    private let summaryLabel = UILabel()
    private let gantt = GanttView(frame: .zero)
    private var buttons: [UIButton] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Sync vs Async"
        view.backgroundColor = .systemBackground

        heartbeatLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        heartbeatLabel.textColor = .systemBlue
        heartbeatLabel.accessibilityIdentifier = "heartbeat"
        let hint = UILabel()
        hint.text = "The heartbeat is updated by the main thread every 100 ms. If it stops, the UI is frozen."
        hint.font = .preferredFont(forTextStyle: .caption2)
        hint.numberOfLines = 0

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 6
        for mode in RunMode.allCases {
            var config = UIButton.Configuration.tinted()
            config.title = mode.title
            config.titleAlignment = .leading
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .leading
            button.accessibilityIdentifier = mode.rawValue
            button.addAction(UIAction { [weak self] _ in self?.run(mode) }, for: .touchUpInside)
            buttons.append(button)
            grid.addArrangedSubview(button)
        }

        explanationLabel.numberOfLines = 0
        explanationLabel.font = .preferredFont(forTextStyle: .footnote)
        summaryLabel.numberOfLines = 0
        summaryLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        summaryLabel.accessibilityIdentifier = "summary"

        let stack = UIStackView(arrangedSubviews: [heartbeatLabel, hint, grid, explanationLabel, summaryLabel, gantt])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.accessibilityIdentifier = "scroll"
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.heartbeat += 1
            self.heartbeatLabel.text = "UI heartbeat: \(self.heartbeat) \(self.heartbeat % 2 == 0 ? "●" : "○")"
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        heartbeatTimer?.invalidate()
    }

    private func run(_ mode: RunMode) {
        buttons.forEach { $0.isEnabled = false }
        explanationLabel.text = mode.explanation
        summaryLabel.text = "Running \(mode.title)…"
        let beatsBefore = heartbeat
        // SYNC_MAIN deliberately blocks right here, on the main thread: the UI freezes.
        engine.run(mode) { [weak self] result in self?.finish(result, beatsBefore: beatsBefore) }
    }

    private func finish(_ result: RunResult, beatsBefore: Int) {
        let ticks = heartbeat - beatsBefore
        let expected = result.totalMs / 100
        let responsive = expected == 0 || ticks * 3 >= expected
        var text = "Done: \(result.mode.rawValue)\nTotal: \(result.totalMs) ms"
        if result.sumOfDurationsMs > 0 {
            text += "  (sum \(result.sumOfDurationsMs) ms, speed-up ×\(String(format: "%.1f", result.speedup)))"
        }
        text += "\nUI heartbeat during run: \(ticks) / ~\(expected) → \(responsive ? "UI stayed RESPONSIVE" : "UI was FROZEN")"
        if !result.note.isEmpty { text += "\n\(result.note)" }
        // Machine-readable line for the UI test
        text += "\n[total=\(result.totalMs) ticks=\(ticks) expected=\(expected) responsive=\(responsive) " +
                "threads=\(Set(result.records.map(\.thread)).count) cancelled=\(result.records.filter { $0.status == .cancelled }.count) " +
                "failed=\(result.records.filter { $0.status == .failed }.count)]"
        summaryLabel.text = text
        summaryLabel.accessibilityLabel = text
        gantt.show(result)
        buttons.forEach { $0.isEnabled = true }
    }
}
