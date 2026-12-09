import UIKit

/// Draws each task as a horizontal bar on a shared time axis, so you SEE sequential vs parallel.
final class GanttView: UIView {

    private var records: [TaskRecord] = []
    private var totalMs = 1
    private let rowHeight: CGFloat = 34
    private let labelWidth: CGFloat = 150
    private var heightConstraint: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
        heightConstraint = heightAnchor.constraint(equalToConstant: 60)
        heightConstraint.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(_ result: RunResult) {
        records = result.records
        totalMs = max(result.totalMs, result.records.map(\.endMs).max() ?? 1, 1)
        heightConstraint.constant = CGFloat(max(records.count, 1)) * rowHeight + 24
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let label: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.label]
        let small: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.secondaryLabel]
        guard !records.isEmpty else {
            ("Run a mode to see its timeline" as NSString).draw(at: CGPoint(x: 4, y: 8), withAttributes: label)
            return
        }
        let chartWidth = bounds.width - labelWidth - 8
        for (i, r) in records.enumerated() {
            let top = CGFloat(i) * rowHeight + 2
            ("\(r.id) \(r.name.prefix(18))" as NSString).draw(at: CGPoint(x: 2, y: top + 2), withAttributes: label)
            (r.thread as NSString).draw(at: CGPoint(x: 2, y: top + 17), withAttributes: small)
            let left = labelWidth + chartWidth * CGFloat(r.startMs) / CGFloat(totalMs)
            let right = labelWidth + chartWidth * CGFloat(max(r.endMs, r.startMs + 1)) / CGFloat(totalMs)
            let color: UIColor = r.status == .done ? .systemGreen : (r.status == .failed ? .systemRed : .systemGray)
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: left, y: top + 4, width: max(right - left, 4), height: rowHeight - 12),
                         cornerRadius: 5).fill()
        }
        ("0" as NSString).draw(at: CGPoint(x: labelWidth, y: bounds.height - 14), withAttributes: small)
        ("\(totalMs) ms" as NSString).draw(at: CGPoint(x: bounds.width - 50, y: bounds.height - 14), withAttributes: small)
    }
}
