import AppKit

struct StatusBarMetric {
    let config: ProviderConfig
    let top: String
    let bottom: String
    let isDimmed: Bool
}

enum StatusBarRenderer {
    /// Template rendering keeps logos and text legible on light/dark menu bars.
    static func image(metrics: [StatusBarMetric]) -> NSImage? {
        guard !metrics.isEmpty else { return nil }
        let topFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
        let bottomFont = topFont
        let iconSize: CGFloat = 14
        let textOffset: CGFloat = 22 // 14pt icon + 8pt breathing room
        let providerGap: CGFloat = 14
        let widths = metrics.map { metric in
            ceil(max((metric.top as NSString).size(withAttributes: [.font: topFont]).width,
                     (metric.bottom as NSString).size(withAttributes: [.font: bottomFont]).width))
        }
        let totalWidth = widths.reduce(0, +) + CGFloat(metrics.count) * textOffset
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
                (metric.top as NSString).draw(at: NSPoint(x: x + textOffset, y: 11),
                                              withAttributes: [.font: topFont, .foregroundColor: color])
                (metric.bottom as NSString).draw(at: NSPoint(x: x + textOffset, y: 1),
                                                 withAttributes: [.font: bottomFont, .foregroundColor: color])
                x += textOffset + widths[index]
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
