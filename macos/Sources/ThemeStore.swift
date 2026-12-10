import SwiftUI
import AppKit

/// 外观模式：跟随系统 / 浅色 / 深色
enum ThemeMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

/// 统一配色：浅色 / 深色两套
struct ThemePalette {
    let isDark: Bool
    let bgColors: [Color]
    let cardFill: Color
    let cardHover: Color
    let borderHairline: Color
    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color
    let accent: Color
    let onAccentText: Color
    let switchTrack: Color

    static let dark = ThemePalette(
        isDark: true,
        bgColors: [Color(red: 0.110, green: 0.110, blue: 0.118),
                   Color(red: 0.157, green: 0.157, blue: 0.165)],
        cardFill: Color(red: 0.173, green: 0.173, blue: 0.180),
        cardHover: Color(red: 0.227, green: 0.227, blue: 0.235),
        borderHairline: Color.white.opacity(0.09),
        textPrimary: Color.white.opacity(0.95),
        textSecondary: Color.white.opacity(0.66),
        textMuted: Color.white.opacity(0.44),
        accent: Color(red: 0.039, green: 0.518, blue: 1.0),
        onAccentText: .white,
        switchTrack: Color.white.opacity(0.16)
    )

    static let light = ThemePalette(
        isDark: false,
        // 整体压成柔和灰调，避免刺眼纯白
        bgColors: [Color(red: 0.851, green: 0.851, blue: 0.867),
                   Color(red: 0.890, green: 0.890, blue: 0.902)],
        cardFill: Color(red: 0.945, green: 0.945, blue: 0.953),
        cardHover: Color(red: 0.918, green: 0.918, blue: 0.929),
        borderHairline: Color.black.opacity(0.12),
        textPrimary: Color.black.opacity(0.86),
        textSecondary: Color.black.opacity(0.56),
        textMuted: Color.black.opacity(0.40),
        accent: Color(red: 0.0, green: 0.478, blue: 1.0),
        onAccentText: .white,
        switchTrack: Color.black.opacity(0.14)
    )

    static func of(dark: Bool) -> ThemePalette { dark ? .dark : .light }
}

/// 全局主题状态，面板与设置窗口共用
@MainActor
final class ThemeStore: ObservableObject {
    @Published var mode: ThemeMode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.key)
            refreshEffective()
        }
    }
    /// 当前实际生效是否为深色
    @Published private(set) var effectiveDark: Bool

    private static let key = "themeMode"
    private var appearanceObserver: NSObjectProtocol?

    init() {
        let raw = UserDefaults.standard.string(forKey: Self.key) ?? ""
        mode = ThemeMode(rawValue: raw) ?? .system
        effectiveDark = Self.systemIsDark()

        appearanceObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshEffective() }
        }
        DistributedNotificationCenter.default.addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // 系统切换明暗时 appearance 需要一帧才更新
                try? await Task.sleep(nanoseconds: 120_000_000)
                self?.refreshEffective()
            }
        }
    }

    var palette: ThemePalette { ThemePalette.of(dark: effectiveDark) }

    var preferredColorScheme: ColorScheme? {
        switch mode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    func refreshEffective() {
        let dark: Bool
        switch mode {
        case .light: dark = false
        case .dark: dark = true
        case .system: dark = Self.systemIsDark()
        }
        if dark != effectiveDark { effectiveDark = dark }
    }

    private static func systemIsDark() -> Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// 细滚动条（覆盖系统粗细）
struct ThinScroller: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollIndicators(.never)
            .overlay(alignment: .trailing) {
                Color.clear.frame(width: 0)
            }
    }
}

extension View {
    func thinScroll() -> some View { modifier(ThinScroller()) }
}