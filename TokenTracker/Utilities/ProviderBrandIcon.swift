import SwiftUI
import AppKit

/// Bundled template SVGs. Custom providers keep their selected SF Symbol.
enum ProviderBrandIcon {
    static func image(for config: ProviderConfig) -> NSImage {
        let brand: String?
        switch config.providerType {
        case .openAI, .codexLocal: brand = "codex"
        case .deepSeek: brand = "deepseek"
        case .miniMax: brand = "minimax"
        case .anthropic, .claudeWeb, .claudeCLI: brand = "claude"
        case .gemini: brand = "gemini"
        case .custom: brand = nil
        }
        if let brand = brand, let image = NSImage(named: "Brand-" + brand) { return image }
        return NSImage(systemSymbolName: config.iconName, accessibilityDescription: config.displayName)
            ?? NSImage(systemSymbolName: "puzzlepiece", accessibilityDescription: config.displayName)!
    }
}

struct ProviderIconView: View {
    let config: ProviderConfig
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: ProviderBrandIcon.image(for: config))
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(config.brandColor)
            .accessibilityLabel(config.displayName)
    }
}
