import SwiftUI

/// Main menu bar popup view showing all provider usage data
struct MenuBarView: View {
    @ObservedObject var viewModel: TokenTrackerViewModel
    var maximumHeight: CGFloat = 900
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeights: [String: CGFloat] = [:]

    private var chromeHeight: CGFloat {
        (measuredHeights["header"] ?? 40) + (measuredHeights["footer"] ?? 46) + 2
    }

    private var panelHeight: CGFloat {
        guard let content = measuredHeights["content"] else { return min(650, maximumHeight) }
        return min(maximumHeight, ceil(chromeHeight + content))
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            headerView
                .measurePanelHeight("header")
            
            Divider()
            
            if viewModel.enabledProviders.isEmpty {
                emptyStateView
                    .measurePanelHeight("content")
            } else {
                // Provider cards
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(viewModel.enabledProviders) { config in
                            if let usage = viewModel.usageData[config.id] {
                                ProviderCardView(viewModel: viewModel, config: config, usage: usage)
                            } else {
                                ProviderCardView(
                                    viewModel: viewModel,
                                    config: config,
                                    usage: .empty(providerId: config.id, providerName: config.displayName)
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .fixedSize(horizontal: false, vertical: true)
                    .measurePanelHeight("content")
                }
                // .hidden still allows macOS to show a scroller for mouse/Always preferences.
                .scrollIndicators(.never)
                .frame(height: max(0, panelHeight - chromeHeight))
                // 优化：当面板不可见时，禁用 ScrollView 交互和潜在更新
                .allowsHitTesting(viewModel.isPopoverVisible)
            }
            
            Divider()
            
            // Footer
            footerView
                .measurePanelHeight("footer")
        }
        .frame(width: 380, height: panelHeight)
        .background {
            if colorScheme == .dark { Color(hex: "1C1D21") }
        }
        .onPreferenceChange(PanelHeightPreference.self) { heights in
            guard heights != measuredHeights else { return }
            measuredHeights = heights
            if let header = heights["header"], let footer = heights["footer"], let content = heights["content"] {
                onHeightChange(min(maximumHeight, ceil(header + footer + 2 + content)))
            }
        }
        .onChange(of: maximumHeight) { _, _ in onHeightChange(panelHeight) }
        // 关键优化：给整个视图一个 ID，随可见性改变而重置，强制释放资源
        .id("MenuBarMainView-\(viewModel.isPopoverVisible)")
    }
    
    // MARK: - Header
    
    private var headerView: some View {
        HStack {
            Image(systemName: "chart.bar.fill")
                .foregroundColor(.orange)
            Text("TokenTracker")
                .font(.headline)
            
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
    
    // MARK: - Empty State
    
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray")
                .font(.system(size: 32))
                .foregroundColor(.secondary)
            Text("还没有启用的平台")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text("点击下方 ⚙ 进入设置添加 API Key")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(height: 150)
        .frame(maxWidth: .infinity)
    }
    
    // MARK: - Footer
    
    private var footerView: some View {
        HStack {
            // Refresh button
            Button(action: {
                Task { await viewModel.refreshAll() }
            }) {
                HStack(spacing: 6) {
                    // 优化：仅在刷新且可见时显示动画图标，否则显示静止图标
                    if viewModel.isRefreshing && viewModel.isPopoverVisible {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption)
                            .rotationEffect(.degrees(viewModel.isRefreshing ? 360 : 0))
                            .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: viewModel.isRefreshing)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    
                    if let time = viewModel.lastRefreshTime {
                        Text(time.shortTimeString)
                            .font(.caption)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.15))
                .foregroundColor(.accentColor)
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(viewModel.isRefreshing)
            
            Spacer()
            
            // Settings button
            Button(action: {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }) {
                Image(systemName: "gearshape")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .foregroundColor(.secondary)
            
            // Quit button
            Button(action: {
                NSApplication.shared.terminate(nil)
            }) {
                Image(systemName: "power")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .foregroundColor(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct PanelHeightPreference: PreferenceKey {
    static let defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private extension View {
    func measurePanelHeight(_ part: String) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: PanelHeightPreference.self, value: [part: geometry.size.height])
            }
        }
    }
}
