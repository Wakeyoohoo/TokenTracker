import SwiftUI
import AppKit
import Combine
import os

@main
struct TokenTrackerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Window("Settings", id: "settings") {
            SettingsView(viewModel: TokenTrackerViewModel.shared)
                .frame(minWidth: 720, minHeight: 560)
        }
        .windowResizability(.automatic)
        .defaultSize(width: 880, height: 700)
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    var statusItem: NSStatusItem!
    var popover: NSPopover!
    private var cancellables = Set<AnyCancellable>()
    private var lastRenderKey: String = ""
    private var freshnessTimer: Timer?
    private let startupLogger = Logger(subsystem: "com.tokentracker", category: "Startup")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let viewModel = TokenTrackerViewModel.shared

        // 创建状态栏项
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.isVisible = viewModel.showStatusBar

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "TokenTracker")
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        // Credential reads start only once the status item exists and never touch the main thread.
        viewModel.startCredentialLoad()
        startupLogger.notice("status item ready")

        // 设置弹窗
        popover = NSPopover()
        popover.contentSize = NSSize(width: 380, height: 650)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: MenuBarView(
            viewModel: viewModel,
            onHeightChange: { [weak self] height in self?.resizePopover(height: height) }))

        // 核心性能优化：通过 debounce (节流) 减少标题更新次数
        Publishers.CombineLatest(viewModel.$providers, viewModel.$usageData)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main) // 150ms 窗口合并重复更新
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &cancellables)

        viewModel.onShowStatusBarChanged = { [weak self] show in
            self?.statusItem.isVisible = show
        }

        // Update age labels even with a long polling interval. This never fetches data.
        freshnessTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateTitle() }
        }

        // 异步启动轮询，不阻塞应用展示
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            viewModel.startPolling()
            self.updateTitle()
        }
    }
    
    func updateTitle() {
        let viewModel = TokenTrackerViewModel.shared
        guard let button = statusItem.button else { return }
        let title = viewModel.menuBarTitle
        let metrics = viewModel.statusBarMetrics
        let renderKey = title + metrics.map { $0.config.providerType.rawValue + $0.config.iconName }.joined()
        
        guard renderKey != lastRenderKey else { return }
        lastRenderKey = renderKey
        button.attributedTitle = NSAttributedString(string: "")
        button.title = ""
        button.imagePosition = .imageOnly
        button.toolTip = title + "\nCodex、MiniMax 显示各周期剩余额度；~ 表示旧快照。其他平台百分比为已用。"
        button.setAccessibilityLabel(title)

        if let image = StatusBarRenderer.image(metrics: metrics) {
            button.image = image
            statusItem.length = image.size.width + 8
        } else {
            button.image = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "TokenTracker")
            statusItem.length = 28
        }
    }

    @objc func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
        } else if let button = statusItem.button {
            // Content can grow when details open, but cannot extend beyond the display.
            let availableHeight = button.window?.screen?.visibleFrame.height ?? 948
            let maximumHeight = max(180, min(900, availableHeight - 48))
            if let host = popover.contentViewController as? NSHostingController<MenuBarView> {
                host.rootView.maximumHeight = maximumHeight
            }
            popover.contentSize.height = min(popover.contentSize.height, maximumHeight)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            // 点击才触发手动刷新，不再频繁在后台请求
            Task { await TokenTrackerViewModel.shared.refreshAll() }
        }
    }

    private func resizePopover(height: CGFloat) {
        // Defer AppKit resizing until SwiftUI has finished the measurement pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let maximum = (self.popover.contentViewController as? NSHostingController<MenuBarView>)?.rootView.maximumHeight ?? 900
            let clamped = min(height, maximum)
            guard abs(self.popover.contentSize.height - clamped) >= 1 else { return }
            self.popover.contentSize = NSSize(width: 380, height: clamped)
        }
    }

    func popoverWillShow(_ notification: Notification) { TokenTrackerViewModel.shared.isPopoverVisible = true }
    func popoverDidClose(_ notification: Notification) { TokenTrackerViewModel.shared.isPopoverVisible = false }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
}
