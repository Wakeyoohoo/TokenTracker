import AppKit
import SwiftUI

// The preview uses fixtures only. It cannot load provider configuration or start polling.
final class TokenTrackerViewModel: ObservableObject {
    @Published var isPopoverVisible = false
    @Published var providers: [ProviderConfig] = []
    @Published var usageData: [String: UsageData] = [:]
    @Published var providerStates: [String: ProviderLoadState] = [:]
    var enabledProviders: [ProviderConfig] { providers.filter { $0.isEnabled } }
    var isRefreshing = false
    var lastRefreshTime: Date? = nil
    func refreshAll() async {}
    func cardStatus(for id: String) -> ProviderCardStatus {
        ProviderLoadState.cardStatus(id, states: providerStates, usage: usageData)
    }
}

@main
struct MenuBarPreview {
    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--always-scrollbars") {
            // Process-local preference only; never change the user's system settings.
            UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": "Always"], forName: UserDefaults.argumentDomain)
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        func config(_ type: ProviderType, name: String) -> ProviderConfig {
            ProviderConfig(id: type.rawValue, displayName: name, iconName: type.defaultIconName,
                           brandColorHex: type.defaultColorHex, isEnabled: true,
                           showInStatusBar: true, apiKey: "", providerType: type, isBuiltIn: true)
        }
        let codex = config(.codexLocal, name: "Codex（本地快照）")
        let deepseek = config(.deepSeek, name: "DeepSeek")
        let minimax = config(.miniMax, name: "MiniMax")
        let gemini = config(.gemini, name: "Google Gemini")
        let metrics = [StatusBarMetric(config: codex, top: "5h 70%", bottom: "7d 20%", isDimmed: false),
                       StatusBarMetric(config: deepseek, top: "¥5.9", bottom: "0%", isDimmed: false),
                       StatusBarMetric(config: minimax, top: "5h 99%", bottom: "7d 75%", isDimmed: false),
                       StatusBarMetric(config: gemini, top: "5h 83%", bottom: "7d 95%",
                                       extraColumns: [StatusBarColumn(top: "5h 100%", bottom: "7d 58%")],
                                       isDimmed: false)]
        for brand in ["codex", "deepseek", "minimax", "claude", "gemini"] {
            precondition(NSImage(named: "Brand-" + brand) != nil, "Missing compiled brand asset: " + brand)
        }
        let image = StatusBarRenderer.image(metrics: metrics)!
        let singleColumnMetrics = Array(metrics.dropLast()) + [
            StatusBarMetric(config: gemini, top: "5h 83%", bottom: "7d 95%", isDimmed: false)
        ]
        let singleColumnImage = StatusBarRenderer.image(metrics: singleColumnMetrics)!
        precondition(image.size.height == 22 && image.size.width > singleColumnImage.size.width
                     && image.size.width < 520 && image.isTemplate,
                     "Two-account menu bar must stay 22pt high and wider than single-account within 520pt")
        precondition(singleColumnImage.size.height == 22 && singleColumnImage.size.width < 400
                     && singleColumnImage.isTemplate)
        func assertNoLetterPrefix(_ title: String) {
            for line in title.components(separatedBy: "\n") {
                let parts = line.components(separatedBy: ": ").dropFirst().joined(separator: ": ")
                    .components(separatedBy: " / ")
                for part in parts {
                    precondition(part.range(of: "^[a-zA-Z] ", options: .regularExpression) == nil,
                                 "Status bar segment must not have single-letter prefix: \(part)")
                }
            }
        }
        let twoColTitle = StatusBarRenderer.menuBarTitle(for: metrics)
        precondition(twoColTitle.contains("Google Gemini: 5h 83% / 7d 95% / 5h 100% / 7d 58%"), twoColTitle)
        assertNoLetterPrefix(twoColTitle)
        let singleColTitle = StatusBarRenderer.menuBarTitle(for: singleColumnMetrics)
        precondition(singleColTitle.contains("Google Gemini: 5h 83% / 7d 95%")
                     && !singleColTitle.contains("5h 100%"), singleColTitle)
        assertNoLetterPrefix(singleColTitle)

        // Verify 1px divider between Gemini's two account columns.
        let geminiOneCol = StatusBarRenderer.image(metrics: [singleColumnMetrics[3]])!
        let geminiTwoCol = StatusBarRenderer.image(metrics: [metrics[3]])!
        let bitmapWidth = Int(ceil(geminiTwoCol.size.width))
        let dividerRep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: bitmapWidth, pixelsHigh: 22,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: dividerRep)
        geminiTwoCol.draw(in: NSRect(origin: .zero, size: geminiTwoCol.size))
        NSGraphicsContext.restoreGraphicsState()
        // Single-column width is 4 + textOffset + col0Width + 4; divider sits at col0End + columnGap / 2.
        let dividerX = Int(geminiOneCol.size.width) - 4 + 5
        let dividerAlpha = dividerRep.colorAt(x: dividerX, y: 11)?.alphaComponent ?? 0
        precondition(dividerAlpha > 0.05 && dividerAlpha < 0.25,
                     "Expected ~0.12 alpha 1px divider at x=\(dividerX), got \(dividerAlpha)")

        var placeholderMetrics = metrics
        placeholderMetrics[3] = StatusBarMetric(config: gemini, top: "5h 83%", bottom: "7d 95%",
                                                extraColumns: [StatusBarColumn(top: "5h —", bottom: "7d —")],
                                                isDimmed: false)
        let placeholderImage = StatusBarRenderer.image(metrics: placeholderMetrics)!
        precondition(placeholderImage.size.height == 22
                     && placeholderImage.size.width > singleColumnImage.size.width
                     && placeholderImage.size.width < image.size.width
                     && placeholderImage.isTemplate)
        let placeholderTitle = StatusBarRenderer.menuBarTitle(for: placeholderMetrics)
        precondition(placeholderTitle.contains("5h — / 7d —"), placeholderTitle)
        assertNoLetterPrefix(placeholderTitle)
        let now = Date()
        var usage = UsageData.empty(providerId: codex.id, providerName: codex.displayName)
        usage.codexQuota = CodexQuotaSnapshot(
            primary: CodexQuotaWindow(usedPercent: 30, windowMinutes: 300, resetsAt: now.addingTimeInterval(7200)),
            secondary: CodexQuotaWindow(usedPercent: 80, windowMinutes: 10080, resetsAt: now.addingTimeInterval(172800)),
            observedAt: now)
        var onlineUsage = usage
        onlineUsage.codexQuota?.source = .online
        var deepseekUsage = UsageData.empty(providerId: deepseek.id, providerName: deepseek.displayName)
        deepseekUsage.currency = "CNY"
        deepseekUsage.remainingBalance = 5.9
        deepseekUsage.totalQuota = 5.9
        deepseekUsage.usedAmount = 0
        var minimaxUsage = UsageData.empty(providerId: minimax.id, providerName: minimax.displayName)
        minimaxUsage.currency = "Percent"
        minimaxUsage.totalQuota = 100
        minimaxUsage.usedAmount = 1
        minimaxUsage.remainingBalance = 99
        minimaxUsage.weeklyRemainingPercent = 75
        minimaxUsage.refreshExpiryTimestamp = now.addingTimeInterval(10800).timeIntervalSince1970
        minimaxUsage.weeklyRefreshExpiryTimestamp = now.addingTimeInterval(259200).timeIntervalSince1970
        minimaxUsage.modelBreakdown = [
            ModelUsage(modelName: "MiniMax-M2.5", inputTokens: 0, outputTokens: 0, cost: 1,
                       totalQuota: 100, remainingQuota: 99, weeklyRemainingPercent: 75),
            ModelUsage(modelName: "MiniMax-M2", inputTokens: 0, outputTokens: 0, cost: 1,
                       totalQuota: 100, remainingQuota: 99, weeklyRemainingPercent: 75)
        ]
        func geminiAccount(_ id: String, _ email: String, active: Bool, selected: Bool,
                           notRead: Bool, fiveHour: Double?, weekly: Double?,
                           secondaryWeekly: Double? = nil, updatedAgo: TimeInterval = 600,
                           source: GeminiAccountSource = .orca) -> GeminiAccountUsage {
            let groups = notRead ? [] : [
                ModelUsage(modelName: "Gemini Models", inputTokens: 0, outputTokens: 0, cost: 0,
                           totalQuota: 100, remainingQuota: fiveHour,
                           refreshExpiryTimestamp: now.addingTimeInterval(9180).timeIntervalSince1970,
                           weeklyRefreshExpiryTimestamp: now.addingTimeInterval(586_980).timeIntervalSince1970,
                           weeklyRemainingPercent: weekly),
                ModelUsage(modelName: "Claude and GPT models", inputTokens: 0, outputTokens: 0, cost: 0,
                           totalQuota: 100, remainingQuota: 100,
                           refreshExpiryTimestamp: now.addingTimeInterval(10800).timeIntervalSince1970,
                           weeklyRefreshExpiryTimestamp: now.addingTimeInterval(172_800).timeIntervalSince1970,
                           weeklyRemainingPercent: secondaryWeekly)
            ]
            return GeminiAccountUsage(accountId: id, email: email, isActive: active, isSelected: selected,
                                      isNotRead: notRead, updatedAt: now.addingTimeInterval(-updatedAgo),
                                      groups: groups, source: source)
        }
        var geminiSingleUsage = UsageData.empty(providerId: gemini.id, providerName: gemini.displayName)
        geminiSingleUsage.currency = "Percent"
        geminiSingleUsage.totalQuota = 100
        geminiSingleUsage.usedAmount = 17.2
        geminiSingleUsage.remainingBalance = 82.8
        geminiSingleUsage.weeklyRemainingPercent = 94.6
        geminiSingleUsage.refreshExpiryTimestamp = now.addingTimeInterval(9180).timeIntervalSince1970
        geminiSingleUsage.weeklyRefreshExpiryTimestamp = now.addingTimeInterval(586_980).timeIntervalSince1970
        geminiSingleUsage.modelBreakdown = [
            ModelUsage(modelName: "Gemini Models", inputTokens: 0, outputTokens: 0, cost: 0,
                       totalQuota: 100, remainingQuota: 82.8,
                       refreshExpiryTimestamp: geminiSingleUsage.refreshExpiryTimestamp,
                       weeklyRefreshExpiryTimestamp: geminiSingleUsage.weeklyRefreshExpiryTimestamp,
                       weeklyRemainingPercent: 94.6),
            ModelUsage(modelName: "Claude and GPT models", inputTokens: 0, outputTokens: 0, cost: 0,
                       totalQuota: 100, remainingQuota: 100, weeklyRemainingPercent: 100)
        ]
        var geminiUsage = UsageData.empty(providerId: gemini.id, providerName: gemini.displayName)
        geminiUsage.currency = "Percent"
        geminiUsage.totalQuota = 100
        geminiUsage.usedAmount = 17.2
        geminiUsage.remainingBalance = 82.8
        geminiUsage.weeklyRemainingPercent = 94.6
        geminiUsage.refreshExpiryTimestamp = now.addingTimeInterval(9180).timeIntervalSince1970
        geminiUsage.weeklyRefreshExpiryTimestamp = now.addingTimeInterval(586_980).timeIntervalSince1970
        geminiUsage.geminiAccounts = [
            geminiAccount("acc-active", "active@example.com", active: true, selected: true,
                          notRead: false, fiveHour: 82.8, weekly: 94.6, secondaryWeekly: 100,
                          updatedAgo: 0, source: .agy),
            geminiAccount("acc-inactive", "inactive@example.com", active: false, selected: false,
                          notRead: false, fiveHour: 100, weekly: 58, secondaryWeekly: 50,
                          updatedAgo: 1800)
        ]
        var geminiNotReadUsage = geminiUsage
        geminiNotReadUsage.geminiAccounts = [
            geminiAccount("acc-active", "active@example.com", active: true, selected: true,
                          notRead: false, fiveHour: 82.8, weekly: 94.6, secondaryWeekly: 100,
                          updatedAgo: 0, source: .agy),
            geminiAccount("acc-inactive", "inactive@example.com", active: false, selected: false,
                          notRead: true, fiveHour: nil, weekly: nil, updatedAgo: 1800)
        ]
        let timeoutModel = TokenTrackerViewModel()
        timeoutModel.providerStates = [deepseek.id: .failed("凭据读取超时，用量暂不可用")]
        let timeoutUsage = UsageData.empty(providerId: deepseek.id, providerName: deepseek.displayName)
        let staleModel = TokenTrackerViewModel()
        staleModel.usageData = [deepseek.id: deepseekUsage]
        staleModel.providerStates = [deepseek.id: .failed("网络请求超时")]
        let content = VStack(alignment: .leading, spacing: 16) {
            Text("统一卡片与菜单栏预览").font(.headline)
            Text("示例数据").font(.caption).foregroundStyle(.secondary)
            Image(nsImage: image).renderingMode(.template).foregroundStyle(.black)
                .padding(.horizontal, 12).frame(height: 34)
                .background(Color(red: 0.91, green: 0.93, blue: 0.96)).clipShape(RoundedRectangle(cornerRadius: 8))
            Image(nsImage: image).renderingMode(.template).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: 34)
                .background(Color(red: 0.12, green: 0.14, blue: 0.18)).clipShape(RoundedRectangle(cornerRadius: 8))
            Text("菜单栏双账号两态：有数 5h 100% / 7d 58%，未读取 5h — / 7d —").font(.caption2).foregroundStyle(.secondary)
            Image(nsImage: placeholderImage).renderingMode(.template).foregroundStyle(.black)
                .padding(.horizontal, 12).frame(height: 34)
                .background(Color(red: 0.91, green: 0.93, blue: 0.96)).clipShape(RoundedRectangle(cornerRadius: 8))
            Image(nsImage: placeholderImage).renderingMode(.template).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: 34)
                .background(Color(red: 0.12, green: 0.14, blue: 0.18)).clipShape(RoundedRectangle(cornerRadius: 8))
            ProviderCardView(viewModel: TokenTrackerViewModel(), config: codex, usage: usage)
            ProviderCardView(viewModel: TokenTrackerViewModel(), config: codex, usage: onlineUsage)
            ProviderCardView(viewModel: TokenTrackerViewModel(), config: deepseek, usage: deepseekUsage)
            ProviderCardView(viewModel: TokenTrackerViewModel(), config: minimax, usage: minimaxUsage)
            ProviderCardView(viewModel: TokenTrackerViewModel(), config: gemini, usage: geminiUsage)
            ProviderCardView(viewModel: TokenTrackerViewModel(), config: gemini, usage: geminiNotReadUsage)
            ProviderCardView(viewModel: TokenTrackerViewModel(), config: gemini, usage: geminiSingleUsage)
            ProviderCardView(viewModel: timeoutModel, config: deepseek, usage: timeoutUsage)
            ProviderCardView(viewModel: staleModel, config: deepseek, usage: deepseekUsage)
            HStack(spacing: 20) {
                ForEach([codex, deepseek, minimax, config(.anthropic, name: "Claude"), config(.gemini, name: "Gemini")]) { provider in
                    VStack(spacing: 5) {
                        ProviderIconView(config: provider, size: 22)
                        Text(provider.providerType == .codexLocal ? "Codex" : provider.displayName).font(.caption2)
                    }
                }
            }
        }
        .padding(20).frame(width: 396).background(Color(nsColor: .windowBackgroundColor))
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = NSAppearance(named: .aqua)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { fatalError("Cannot render preview") }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let path = CommandLine.arguments[1]
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        print("Brand asset and renderer checks passed; wrote fixture preview (\(Int(size.width))×\(Int(size.height)))")

        // Render the same fixtures in dark mode for contrast review.
        let darkHosting = NSHostingView(rootView: content.environment(\.colorScheme, .dark))
        darkHosting.frame = hosting.frame
        window.contentView = darkHosting
        darkHosting.appearance = NSAppearance(named: .darkAqua)
        darkHosting.layoutSubtreeIfNeeded()
        if let darkBitmap = darkHosting.bitmapImageRepForCachingDisplay(in: darkHosting.bounds) {
            darkHosting.cacheDisplay(in: darkHosting.bounds, to: darkBitmap)
            let darkPath = (path as NSString).deletingPathExtension + "-dark.png"
            try darkBitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: darkPath))
        }

        // Exercise the real menu's measured height using account-free fixture updates.
        let model = TokenTrackerViewModel()
        // Per-account Gemini content can exceed the production cap; measure it first, then cap at 900.
        model.providers = [codex, deepseek, minimax, gemini]
        model.usageData = [codex.id: usage, deepseek.id: deepseekUsage,
                           minimax.id: minimaxUsage, gemini.id: geminiUsage]
        model.isPopoverVisible = true
        var heights: [CGFloat] = []
        var panelWindow: NSWindow?
        let panel = NSHostingView(rootView: MenuBarView(viewModel: model, maximumHeight: 1400) { height in
            heights.append(height)
            panelWindow?.setContentSize(NSSize(width: 380, height: height))
        })
        panelWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 650),
                               styleMask: .borderless, backing: .buffered, defer: false)
        panelWindow!.contentView = panel
        func settle() {
            for _ in 0..<12 {
                panel.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            }
        }
        settle()
        let contentHeight = heights.last ?? 0
        precondition(contentHeight > 900 && contentHeight < 1400,
                     "Per-account content must exceed the 900pt menu cap: \(heights)")
        panel.rootView.maximumHeight = 900
        settle()
        let compactHeight = heights.last ?? 0
        precondition(compactHeight == 900, "Menu must cap overflowing content at 900pt: \(heights)")
        var tall = minimaxUsage
        tall.errorMessage = Array(repeating: "示例长内容，用于验证自动增高和高度上限。", count: 35).joined(separator: "\n")
        model.usageData[minimax.id] = tall
        settle()
        precondition(heights.last == 900, "Tall content must stop at 900pt: \(heights)")
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
        }
        let nativeScrollViews = scrollViews(in: panel)
        precondition(!nativeScrollViews.isEmpty, "The fixture must exercise a native scrolling view")
        for scroll in nativeScrollViews {
            print("Native scroll state: style=\(scroll.scrollerStyle.rawValue), vertical=\(scroll.hasVerticalScroller), horizontal=\(scroll.hasHorizontalScroller), verticalHidden=\(String(describing: scroll.verticalScroller?.isHidden)), viewportWidth=\(scroll.contentView.bounds.width)")
            precondition(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller,
                         "Scroll indicators must stay absent even with the Always preference")
            precondition(scroll.contentView.bounds.width == 380,
                         "An invisible scroller must not reserve layout width")
            let oldY = scroll.contentView.bounds.minY
            let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: -150, wheel2: 0, wheel3: 0)!
            scroll.scrollWheel(with: NSEvent(cgEvent: wheel)!)
            settle()
            precondition(scroll.contentView.bounds.minY > oldY,
                         "Wheel scrolling must still work with indicators disabled")
            print("Native wheel check passed: scroll offset \(oldY) → \(scroll.contentView.bounds.minY)")
        }
        panel.rootView.maximumHeight = 620
        settle()
        precondition(heights.last == 620, "Smaller display cap must apply: \(heights)")
        model.usageData[minimax.id] = minimaxUsage
        panel.rootView.maximumHeight = 900
        settle()
        precondition(abs((heights.last ?? 0) - compactHeight) <= 1, "Collapsing content must restore height: \(heights)")
        precondition(panel.frame.width == 380, "Scrolling must preserve panel width")
        print("Adaptive menu checks passed: content overflow, 900pt cap, smaller display limit, collapse, fixed 380pt width")
    }
}
