import AppKit
import SwiftUI

extension Notification.Name {
    static let altarePanelContentChanged = Notification.Name("altarePanelContentChanged")
    /// 从右键菜单请求打开设置页
    static let altareOpenSettings = Notification.Name("altareOpenSettings")
}

/// 带上三角的气泡形状
struct PanelBubbleShape: Shape {
    var cornerRadius: CGFloat = 14
    var arrowCenterX: CGFloat = 0
    var arrowWidth: CGFloat = 22
    var arrowHeight: CGFloat = 9

    func path(in rect: CGRect) -> Path {
        let minX = rect.minX, maxX = rect.maxX
        let minY = rect.minY + arrowHeight
        let maxY = rect.maxY
        let r = min(cornerRadius, min(rect.width, maxY - minY) / 2)

        let clampedX = min(max(arrowCenterX, minX + r + arrowWidth * 0.65),
                           maxX - r - arrowWidth * 0.65)
        let aLeft = clampedX - arrowWidth / 2
        let aRight = clampedX + arrowWidth / 2
        let tipY = rect.minY

        var p = Path()
        p.move(to: CGPoint(x: minX + r, y: minY))
        p.addLine(to: CGPoint(x: aLeft - 3, y: minY))
        p.addCurve(to: CGPoint(x: clampedX - 2.3, y: tipY + 1.5),
                   control1: CGPoint(x: aLeft + 1.6, y: minY),
                   control2: CGPoint(x: clampedX - 4.8, y: tipY + 3.4))
        p.addQuadCurve(to: CGPoint(x: clampedX + 2.3, y: tipY + 1.5),
                       control: CGPoint(x: clampedX, y: tipY))
        p.addCurve(to: CGPoint(x: aRight + 3, y: minY),
                   control1: CGPoint(x: clampedX + 4.8, y: tipY + 3.4),
                   control2: CGPoint(x: aRight - 1.6, y: minY))
        p.addLine(to: CGPoint(x: maxX - r, y: minY))
        p.addArc(tangent1End: CGPoint(x: maxX, y: minY),
                 tangent2End: CGPoint(x: maxX, y: minY + r), radius: r)
        p.addLine(to: CGPoint(x: maxX, y: maxY - r))
        p.addArc(tangent1End: CGPoint(x: maxX, y: maxY),
                 tangent2End: CGPoint(x: maxX - r, y: maxY), radius: r)
        p.addLine(to: CGPoint(x: minX + r, y: maxY))
        p.addArc(tangent1End: CGPoint(x: minX, y: maxY),
                 tangent2End: CGPoint(x: minX, y: maxY - r), radius: r)
        p.addLine(to: CGPoint(x: minX, y: minY + r))
        p.addArc(tangent1End: CGPoint(x: minX, y: minY),
                 tangent2End: CGPoint(x: minX + r, y: minY), radius: r)
        p.closeSubpath()
        return p
    }
}

/// 状态栏项 + 弹出主面板（参照 GPanel）
@MainActor
final class StatusBarController: NSObject {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    private var panel: NSPanel?
    private var monitor: Any?
    private var store: Store?
    private var theme: ThemeStore?
    /// 当前箭头相对面板左边缘的位置，重排时复用
    private var arrowOffsetX: CGFloat = 0
    private let arrowHeight: CGFloat = 9

    func install(store: Store, theme: ThemeStore) {
        self.store = store
        self.theme = theme
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = BadgeRenderer.menuBarImage()
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(handleClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Altare AFK（右键更多）"
        }
        statusItem = item

        NotificationCenter.default.addObserver(
            forName: .altarePanelContentChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.relayout() }
        }
    }

    @objc private func handleClick() {
        // 右键弹菜单（含退出），左键开关面板
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showMenu()
        } else {
            togglePanel()
        }
    }

    private func showMenu() {
        closePanel()
        guard let statusItem else { return }
        let menu = NSMenu()

        let pauseItem = NSMenuItem(
            title: (store?.isRunning ?? true) ? "暂停挂机" : "继续挂机",
            action: #selector(toggleRunning), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Altare AFK", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        // 用完立刻摘掉，否则左键也会弹菜单
        statusItem.menu = nil
    }

    @objc private func toggleRunning() {
        guard let store else { return }
        store.setRunning(!store.isRunning)
    }

    @objc private func openSettings() {
        showPanel()
        NotificationCenter.default.post(name: .altareOpenSettings, object: nil)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    @objc private func togglePanel() {
        if let panel, panel.isVisible {
            closePanel()
        } else {
            showPanel()
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 420),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.isMovable = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return p
    }

    private func hostView(arrowX: CGFloat) -> NSView? {
        guard let store, let theme else { return nil }
        let root = PanelRootView()
            .environmentObject(store)
            .environmentObject(theme)
            .panelSurface(theme, arrowX: arrowX)
        return NSHostingView(rootView: AnyView(root))
    }

    private func showPanel() {
        guard let button = statusItem?.button, let buttonWindow = button.window else { return }
        if panel == nil { panel = makePanel() }
        guard let panel else { return }

        // 先算位置，再用最终箭头位置只创建一次内容视图，避免重复实例
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var originX = buttonRect.midX - panel.frame.width / 2
        if let screen = buttonWindow.screen {
            let vf = screen.visibleFrame
            originX = min(max(originX, vf.minX + 8), vf.maxX - panel.frame.width - 8)
        }
        let arrowX = buttonRect.midX - originX
        arrowOffsetX = arrowX

        guard let host = hostView(arrowX: arrowX) else { return }
        panel.contentView = host

        var size = host.fittingSize
        size.width = max(240, size.width)
        size.height = max(120, size.height)

        let originY = buttonRect.minY - size.height + arrowHeight * 0.5
        panel.setFrame(NSRect(x: originX, y: originY, width: size.width, height: size.height),
                       display: true)

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
        startOutsideMonitor()
    }

    /// 内容高度变化后按新尺寸重排面板，保持顶部贴合菜单栏
    private func relayout() {
        guard let panel, panel.isVisible,
              let button = statusItem?.button,
              let buttonWindow = button.window,
              let host = panel.contentView else { return }

        // 只读取现有 contentView 的新尺寸，不重建视图，避免打断交互
        host.invalidateIntrinsicContentSize()
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        size.width = max(240, size.width)
        size.height = max(120, size.height)

        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var originX = buttonRect.midX - size.width / 2
        if let screen = buttonWindow.screen {
            let vf = screen.visibleFrame
            originX = min(max(originX, vf.minX + 8), vf.maxX - size.width - 8)
        }
        let originY = buttonRect.minY - size.height + arrowHeight * 0.5

        let target = NSRect(x: originX, y: originY, width: size.width, height: size.height)
        if abs(panel.frame.height - target.height) > 0.5
            || abs(panel.frame.origin.y - target.origin.y) > 0.5
            || abs(panel.frame.width - target.width) > 0.5 {
            panel.setFrame(target, display: true, animate: false)
        }
    }

    private func closePanel() {
        stopOutsideMonitor()
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
            panel.alphaValue = 1
        })
    }

    private func startOutsideMonitor() {
        stopOutsideMonitor()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                guard let self, let panel = self.panel else { return }
                // 点在面板内部或状态栏按钮上时不关闭
                if panel.frame.contains(NSEvent.mouseLocation) { return }
                if let button = self.statusItem?.button, let win = button.window {
                    let r = win.convertToScreen(button.convert(button.bounds, to: nil))
                    if r.contains(NSEvent.mouseLocation) { return }
                }
                self.closePanel()
            }
        }
    }

    private func stopOutsideMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}