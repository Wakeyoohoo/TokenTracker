import AppKit

struct StatusBarMetric {
    let config: ProviderConfig
    let top: String
    let bottom: String
    /// Extra two-line account columns drawn after the primary column.
    var extraColumns: [StatusBarColumn] = []
    let isDimmed: Bool
}

enum StatusBarRenderer {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
    private static let columnGap: CGFloat = 10

    /// Formats tooltip / VoiceOver text for all status bar metrics and their extra columns.
    static func menuBarTitle(for metrics: [StatusBarMetric]) -> String {
        let rows = metrics.map { metric in
            let columns = [metric.top, metric.bottom] + metric.extraColumns.flatMap { [$0.top, $0.bottom] }
            let details = columns.joined(separator: " / ")
            return "\(metric.config.displayName): \(details)\(metric.isDimmed ? "（快照过期或数据不可用）" : "")"
        }
        return rows.isEmpty ? "TokenTracker" : rows.joined(separator: "\n")
    }

    /// Template rendering keeps logos and text legible on light/dark menu bars.
    static func image(metrics: [StatusBarMetric]) -> NSImage? {
        guard !metrics.isEmpty else { return nil }
        let iconSize: CGFloat = 14
        let textOffset: CGFloat = 22 // 14pt icon + 8pt breathing room
        let providerGap: CGFloat = 14
        func width(_ column: StatusBarColumn) -> CGFloat {
            ceil(max((column.top as NSString).size(withAttributes: [.font: font]).width,
                     (column.bottom as NSString).size(withAttributes: [.font: font]).width))
        }
        let columns = metrics.map { [StatusBarColumn(top: $0.top, bottom: $0.bottom)] + $0.extraColumns }
        let columnWidths = columns.map { $0.map(width) }
        let accountGaps = columns.reduce(0) { $0 + max($1.count - 1, 0) }
        let totalWidth = columnWidths.flatMap { $0 }.reduce(0, +) + CGFloat(metrics.count) * textOffset
            + CGFloat(accountGaps) * columnGap
            + CGFloat(max(metrics.count - 1, 0)) * providerGap + 8
        let image = NSImage(size: NSSize(width: totalWidth, height: 22), flipped: false) { _ in
            var x: CGFloat = 4
            for (index, metric) in metrics.enumerated() {
                let opacity: CGFloat = metric.isDimmed ? 0.45 : 1
                let icon = ProviderBrandIcon.image(for: metric.config)
                let scale = min(iconSize / max(icon.size.width, 1),
                                iconSize / max(icon.size.height, 1))
                let fittedSize = NSSize(width: icon.size.width * scale, height: icon.size.height * scale)
                icon.draw(
                    in: NSRect(x: x + (iconSize - fittedSize.width) / 2,
                               y: 4 + (iconSize - fittedSize.height) / 2,
                               width: fittedSize.width, height: fittedSize.height),
                    from: .zero, operation: .sourceOver, fraction: opacity)
                let color = NSColor.black.withAlphaComponent(opacity)
                for (columnIndex, column) in columns[index].enumerated() {
                    if columnIndex > 0 {
                        NSColor.black.withAlphaComponent(0.12).setFill()
                        NSRect(x: x + columnGap / 2, y: 5, width: 1, height: 12).fill()
                        x += columnGap
                    } else {
                        x += textOffset
                    }
                    (column.top as NSString).draw(at: NSPoint(x: x, y: 11),
                                                  withAttributes: [.font: font, .foregroundColor: color])
                    (column.bottom as NSString).draw(at: NSPoint(x: x, y: 1),
                                                     withAttributes: [.font: font, .foregroundColor: color])
                    x += columnWidths[index][columnIndex]
                }
                if index < metrics.count - 1 {
                    NSColor.black.withAlphaComponent(0.12).setFill()
                    NSRect(x: x + 6, y: 5, width: 1, height: 12).fill()
                    x += providerGap
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
