import AppKit
import SwiftUI

/// 读取打包的 Logo 资源作为图标
enum BadgeRenderer {
    static func menuBarImage() -> NSImage {
        load(ptSize: 18)
    }

    static func headerImage() -> NSImage {
        load(ptSize: 22)
    }

    private static func load(ptSize: CGFloat) -> NSImage {
        if let url = Bundle.main.url(forResource: "MenuIcon", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            let copy = image.copy() as? NSImage ?? image
            copy.size = NSSize(width: ptSize, height: ptSize)
            copy.isTemplate = false
            return copy
        }
        return fallback(ptSize: ptSize)
    }

    /// 资源缺失时的兜底图标
    private static func fallback(ptSize: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: ptSize, height: ptSize))
        image.lockFocus()
        let rect = NSRect(x: 0, y: 0, width: ptSize, height: ptSize)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: rect, xRadius: ptSize * 0.22, yRadius: ptSize * 0.22).fill()
        NSColor.black.setFill()
        let bar = ptSize * 0.26
        NSBezierPath(roundedRect: NSRect(x: ptSize * 0.26, y: ptSize * 0.56,
                                         width: ptSize * 0.42, height: bar),
                     xRadius: bar * 0.3, yRadius: bar * 0.3).fill()
        NSBezierPath(roundedRect: NSRect(x: ptSize * 0.32, y: ptSize * 0.18,
                                         width: ptSize * 0.42, height: bar),
                     xRadius: bar * 0.3, yRadius: bar * 0.3).fill()
        image.unlockFocus()
        return image
    }
}