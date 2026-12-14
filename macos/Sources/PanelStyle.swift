import SwiftUI
import AppKit

enum PanelMetrics {
    static let contentWidth: CGFloat = 372
    static let outerInset: CGFloat = 10
    static let arrowHeight: CGFloat = 9
}

/// 面板表面：背景渐变 + 描边，无阴影
struct PanelSurface: ViewModifier {
    @ObservedObject var theme: ThemeStore
    let arrowCenterX: CGFloat

    private var palette: ThemePalette { theme.palette }

    func body(content: Content) -> some View {
        let shape = PanelBubbleShape(cornerRadius: 16,
                                     arrowCenterX: arrowCenterX,
                                     arrowWidth: 22,
                                     arrowHeight: PanelMetrics.arrowHeight)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(
                LinearGradient(colors: palette.bgColors,
                               startPoint: .top, endPoint: .bottom)
            )
            .clipShape(shape)
            .overlay(shape.stroke(palette.borderHairline, lineWidth: 1))
    }
}

extension View {
    func panelSurface(_ theme: ThemeStore, arrowX: CGFloat) -> some View {
        modifier(PanelSurface(theme: theme, arrowCenterX: arrowX))
    }
}

/// 卡片容器
struct SurfaceCard<Content: View>: View {
    let palette: ThemePalette
    var cornerRadius: CGFloat = 10
    @ViewBuilder var content: () -> Content

    init(palette: ThemePalette,
         cornerRadius: CGFloat = 10,
         @ViewBuilder content: @escaping () -> Content) {
        self.palette = palette
        self.cornerRadius = cornerRadius
        self.content = content
    }

    var body: some View {
        content()
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(palette.borderHairline, lineWidth: 1)
            )
    }
}

/// 方形图标按钮
struct IconPillButton: View {
    let systemName: String
    let palette: ThemePalette
    var tint: Color? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(tint ?? palette.textSecondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovered ? palette.cardHover : palette.cardFill)
                        .animation(.easeOut(duration: 0.12), value: hovered)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(palette.borderHairline, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// 卡片标题栏小文字按钮
struct TextButton: View {
    let title: String
    let palette: ThemePalette
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, palette: ThemePalette, action: @escaping () -> Void) {
        self.title = title
        self.palette = palette
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(hovered ? palette.accent : palette.textMuted)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}