import SwiftUI

/// Shared card layout for balances, subscription quotas, and local observations.
struct ProviderCardView: View {
    @ObservedObject var viewModel: TokenTrackerViewModel
    let config: ProviderConfig
    let usage: UsageData

    @State private var isExpanded = false
    @Environment(\.colorScheme) private var colorScheme

    private var secondaryText: Color {
        colorScheme == .dark ? Color(hex: "C4C6CE") : Color.secondary
    }

    var body: some View {
        Group {
            if viewModel.isPopoverVisible {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    cardContent(now: context.date)
                }
            } else {
                cardContent(now: Date())
            }
        }
        .padding(12)
        // Opaque dark surfaces keep contrast stable over bright windows behind the popover.
        .background(RoundedRectangle(cornerRadius: 10).fill(
            colorScheme == .dark ? Color(hex: "292B31") : Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(
            config.brandColor.opacity(colorScheme == .dark ? 0.38 : 0.16), lineWidth: 1))
    }

    private func cardContent(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProviderIconView(config: config, size: 18)
                Text(config.providerType == .codexLocal ? "Codex" : config.displayName)
                    .font(.subheadline).fontWeight(.semibold)
                Spacer()
                Text(sourceLabel)
                    .font(.caption2).foregroundStyle(secondaryText)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.08), in: Capsule())
            }

            if let error = usage.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange).textSelection(.enabled)
            }

            switch viewModel.cardStatus(for: config.id) {
            case .unavailable(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange).textSelection(.enabled)
            case .stale(let lastUpdated):
                Label("上次更新于 \(lastUpdated.formatted(date: .abbreviated, time: .shortened))",
                      systemImage: "clock.arrow.circlepath")
                    .font(.caption2).foregroundStyle(.orange)
            case .loading, .fresh:
                EmptyView()
            }

            if config.providerType == .codexLocal {
                codexRow(usage.codexQuota?.primary, fallback: "短周期", now: now)
                codexRow(usage.codexQuota?.secondary, fallback: "长周期", now: now)
                if usage.codexQuota?.isStale(at: now) == true {
                    Label(codexSnapshotIsOnline
                          ? "额度文件超过 15 分钟未更新，检查定时刷新任务。"
                          : "旧快照，仅供参考；正常使用 Codex 后刷新。",
                          systemImage: "clock.badge.exclamationmark")
                        .font(.caption2).foregroundStyle(.orange)
                }
            } else {
                if config.providerType == .gemini, let accounts = usage.geminiAccounts, !accounts.isEmpty {
                    geminiAccountSections(accounts, now: now)
                } else if (config.providerType == .miniMax || config.providerType == .gemini) && isPercentQuota {
                    quotaRow(label: "5h", remaining: remainingAmount, reset: usage.refreshExpiryTimestamp, now: now)
                    quotaRow(label: "7d", remaining: usage.weeklyRemainingPercent,
                             reset: usage.weeklyRefreshExpiryTimestamp, now: now)
                } else {
                    providerSummary(now: now)
                }
            }

            if usage.totalTokens > 0 {
                HStack {
                    Text("输入 \(usage.inputTokens.formattedTokens)")
                    Text("输出 \(usage.outputTokens.formattedTokens)")
                    Spacer()
                    Text("合计 \(usage.totalTokens.formattedTokens)")
                }
                .font(.caption2).foregroundStyle(secondaryText).monospacedDigit()
            }

            if !usage.modelBreakdown.isEmpty {
                modelDetails(now: now)
            }

            HStack {
                Text(footerLabel)
                Spacer()
                Text(config.providerType == .codexLocal && usage.codexQuota == nil ? "—"
                     : observationTime.formatted(date: .abbreviated, time: .shortened))
                    .monospacedDigit()
            }
            .font(.caption2).foregroundStyle(secondaryText)

            if config.providerType == .codexLocal {
                Text(codexSnapshotIsOnline ? "在线额度，来自本机 Codex 登录账号" : "本机快照，未核验当前账号或工作区")
                    .font(.caption2).foregroundStyle(secondaryText)
                    .help(codexSnapshotIsOnline
                          ? "由 scripts/codex-usage.py 经 codex app-server 获取，不记录 token。"
                          : "定时脚本在线取数失败时读取的本机会话快照。快照可能过期，不代表 API 余额或 Token 消耗。")
            }
        }
    }

    private func codexRow(_ window: CodexQuotaWindow?, fallback: String, now: Date) -> some View {
        metricRow(
            title: "\(window?.compactLabel(fallback: fallback) ?? fallback) · 剩余",
            value: window.map { percent($0.remainingPercent) } ?? "—",
            remainingFraction: window.map { $0.remainingPercent / 100 },
            detail: window.map { "已用 \(percent($0.usedPercent))" } ?? "额度未提供",
            trailing: window.map { resetText($0.resetsAt?.timeIntervalSince1970, now: now) })
    }

    private func quotaRow(label: String, remaining: Double?, reset: TimeInterval?, now: Date) -> some View {
        metricRow(title: "\(label) · 剩余", value: remaining.map(percent) ?? "—",
                  remainingFraction: remaining.map { $0 / 100 },
                  detail: remaining.map { "已用 \(percent(100 - $0))" } ?? "额度未提供",
                  trailing: resetText(reset, now: now))
    }

    private func geminiAccountSections(_ accounts: [GeminiAccountUsage], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(accounts) { account in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(account.displayName)
                            .font(.caption).fontWeight(.semibold)
                            .lineLimit(1).truncationMode(.middle)
                        if account.isCurrent {
                            Text("当前使用")
                                .font(.caption2).fontWeight(.medium)
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        Spacer(minLength: 0)
                    }
                    if account.isNotRead {
                        HStack(spacing: 4) {
                            Image(systemName: "eye.slash")
                            Text("未读取")
                            Spacer(minLength: 0)
                        }
                        .font(.caption2).foregroundStyle(secondaryText)
                    } else {
                        if let cache = account.cacheLabel() {
                            Text(cache).font(.caption2).foregroundStyle(secondaryText)
                        }
                        ForEach(account.groups) { group in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(group.modelName)
                                    .font(.caption2).fontWeight(.medium).foregroundStyle(secondaryText)
                                quotaRow(label: "5h", remaining: group.remainingQuota,
                                         reset: group.refreshExpiryTimestamp, now: now)
                                quotaRow(label: "7d", remaining: group.weeklyRemainingPercent,
                                         reset: group.weeklyRefreshExpiryTimestamp, now: now)
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func providerSummary(now: Date) -> some View {
        // DeepSeek supplies a current balance, not a lifetime allowance. Do not draw
        // a quota bar from the old provider's synthetic totalQuota/usedAmount values.
        let percentage = config.providerType == .deepSeek ? nil : usage.usagePercentage
        let remaining = remainingAmount
        let isPercentage = isPercentQuota
        let title = isCurrencyQuota ? "账户 · 剩余余额" : "当前额度 · 剩余"
        let value = remaining.map { isPercentage ? percent($0) : formatAmount($0) }
            ?? (usage.cost > 0 ? formatAmount(usage.cost) : "—")
        let detail: String
        if config.providerType == .deepSeek {
            detail = "可用余额"
        } else if let percentage = percentage {
            detail = "已用 \(percent(percentage * 100))"
        } else if let total = usage.totalQuota {
            detail = "总量 \(formatAmount(total))"
        } else {
            detail = usage.cost > 0 ? "统计费用" : "尚无额度数据"
        }
        return VStack(alignment: .leading, spacing: 5) {
            metricRow(title: remaining == nil && usage.cost > 0 ? "统计费用" : title,
                      value: value, remainingFraction: percentage.map { 1 - $0 }, detail: detail,
                      trailing: usage.refreshExpiryTimestamp.map { resetText($0, now: now) })
            if let weekly = usage.weeklyRefreshExpiryTimestamp {
                HStack {
                    Text("周额度重置")
                    Spacer()
                    Text(resetText(weekly, now: now))
                }
                .font(.caption2).foregroundStyle(secondaryText).monospacedDigit()
            }
        }
    }

    private func metricRow(title: String, value: String, remainingFraction: Double?,
                           detail: String, trailing: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.caption).foregroundStyle(secondaryText)
                Spacer()
                Text(value).font(.system(size: 14, weight: .semibold)).monospacedDigit()
            }
            if let fraction = remainingFraction, fraction.isFinite {
                let remaining = min(max(fraction, 0), 1)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.secondary.opacity(0.13))
                        Capsule().fill(progressColor(used: 1 - remaining))
                            .frame(width: geometry.size.width * remaining)
                    }
                }
                .frame(height: 6)
                .accessibilityLabel("剩余 \(percent(remaining * 100))")
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(detail)
                Spacer(minLength: 4)
                if let trailing = trailing { Text(trailing).multilineTextAlignment(.trailing) }
            }
            .font(.caption2).foregroundStyle(secondaryText).monospacedDigit()
        }
    }

    private func modelDetails(now: Date) -> some View {
        VStack(spacing: 10) {
            Divider()
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                HStack {
                    Text((config.providerType == .miniMax || config.providerType == .gemini)
                         ? "模型额度明细" : "模型消耗明细")
                    Spacer()
                    Text("\(usage.modelBreakdown.count) 个")
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                }
                .font(.caption).foregroundStyle(secondaryText).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(usage.modelBreakdown) { model in
                        let remaining = isPercentQuota ? model.remainingQuota : model.remainingQuota
                            ?? model.totalQuota.map { max($0 - model.cost, 0) }
                        let fraction = model.totalQuota.flatMap { total in
                            total > 0 ? remaining.map { $0 / total } : nil
                        }
                        Text(model.modelName).font(.caption).fontWeight(.medium)
                        if (config.providerType == .miniMax || config.providerType == .gemini) && isPercentQuota {
                            quotaRow(label: "5h", remaining: remaining, reset: model.refreshExpiryTimestamp, now: now)
                            quotaRow(label: "7d", remaining: model.weeklyRemainingPercent,
                                     reset: model.weeklyRefreshExpiryTimestamp, now: now)
                        } else {
                            metricRow(title: "剩余",
                                      value: remaining.map { isPercentQuota ? percent($0) : formatAmount($0) }
                                        ?? model.cost.formattedCurrency(usage.currency),
                                      remainingFraction: fraction,
                                      detail: fraction.map { "已用 \(percent((1 - $0) * 100))" } ?? "消耗金额",
                                      trailing: model.refreshExpiryTimestamp.map { resetText($0, now: now) })
                        }
                        if model.totalTokens > 0 {
                            Text("输入 \(model.inputTokens.formattedTokens) · 输出 \(model.outputTokens.formattedTokens)")
                                .font(.caption2).foregroundStyle(secondaryText).monospacedDigit()
                        }
                        if !isPercentQuota, let weekly = model.weeklyRefreshExpiryTimestamp {
                            Text("周重置 · " + resetText(weekly, now: now))
                                .font(.caption2).foregroundStyle(secondaryText)
                        }
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var observationTime: Date { usage.codexQuota?.observedAt ?? usage.fetchedAt }

    private var footerLabel: String {
        if config.providerType == .codexLocal { return codexSnapshotIsOnline ? "在线更新" : "快照记录" }
        // Per-account Gemini rows carry their own read time; this footer is only the app refresh.
        if config.providerType == .gemini && usage.geminiAccounts != nil { return "刷新" }
        return "更新"
    }

    private var codexSnapshotIsOnline: Bool {
        usage.codexQuota?.resolvedSource == .online
    }

    private var sourceLabel: String {
        switch config.providerType {
        case .codexLocal: return usage.codexQuota?.sourceLabel() ?? "暂无数据"
        case .deepSeek: return "API 余额"
        case .miniMax: return isPercentQuota ? "订阅额度" : "API 额度"
        case .gemini:
            if let primary = usage.geminiPrimaryAccount {
                return primary.resolvedSource == .agy ? "antigravity · agy" : "antigravity · orca 回退"
            }
            return "antigravity · agy"
        default: return "用量统计"
        }
    }

    private var isPercentQuota: Bool {
        usage.currency == "Percent"
            || (config.providerType == .miniMax && !usage.modelBreakdown.isEmpty
                && usage.modelBreakdown.allSatisfy { $0.totalQuota == 100 })
    }

    private var isCurrencyQuota: Bool {
        let currency = usage.currency
        return !currency.isEmpty && currency != "Tokens" && currency != "Percent"
            && !currency.contains("单位") && !currency.contains("额度")
    }

    private var remainingAmount: Double? {
        if let remaining = usage.remainingBalance { return remaining }
        // Preserve a real zero even when older providers encode an exhausted balance as nil.
        if config.providerType != .deepSeek, let total = usage.totalQuota, let used = usage.usedAmount {
            return max(total - used, 0)
        }
        return nil
    }

    private func formatAmount(_ value: Double) -> String {
        isCurrencyQuota ? value.formattedBalanceValue(usage.currency) : value.formattedQuotaValue
    }

    private func percent(_ value: Double) -> String {
        value.isFinite ? String(format: "%.0f%%", value) : "—"
    }

    private func progressColor(used: Double) -> Color {
        if used > 0.9 { return .red }
        if used > 0.7 { return .orange }
        return config.brandColor
    }

    private func resetText(_ timestamp: TimeInterval?, now: Date) -> String {
        guard let timestamp = timestamp, timestamp.isFinite else { return "重置时间未知" }
        let seconds = max(timestamp - now.timeIntervalSince1970, 0)
        guard seconds > 0 else { return "待重置数据更新" }
        let roundedMinutes = ceil(seconds / 60)
        guard roundedMinutes < Double(Int.max) else { return "重置时间未知" }
        let minutes = Int(roundedMinutes)
        let days = minutes / 1440
        let hours = (minutes % 1440) / 60
        let remainder = minutes % 60
        if days > 0 { return "\(days)天\(hours)小时后重置" }
        return "\(hours)小时\(remainder)分钟后重置"
    }
}
