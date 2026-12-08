import AppKit
import SwiftUI

/// 全屏遮罩窗口管理。系统服务层，负责创建/显示/隐藏覆盖所有屏幕的遮罩。
///
/// 关键窗口属性（对应需求"强提醒"）：
/// - level = .screenSaver：盖住几乎所有窗口层级。
/// - collectionBehavior 含 .canJoinAllSpaces + .fullScreenAuxiliary：跨所有 Space，
///   且能出现在别的 App 的全屏 Space 之上（这是"盖住全屏 App"的关键）。
@MainActor
final class OverlayPresenter {

    private var window: NSWindow?

    /// 显示遮罩，内容由 SwiftUI view 提供。
    func show<Content: View>(content: Content) {
        if window == nil {
            createWindow()
        }
        guard let window else { return }

        let hosting = NSHostingView(rootView: content)
        hosting.frame = window.frame
        window.contentView = hosting

        // 每次显示都重新覆盖所有屏幕（应对屏幕热插拔/分辨率变化）。
        window.setFrame(Self.screenUnionFrame(), display: true)
        hosting.frame = window.contentView?.frame ?? window.frame

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// 隐藏遮罩。
    func hide() {
        window?.orderOut(nil)
        window?.contentView = nil
    }

    private func createWindow() {
        let screenFrame = Self.screenUnionFrame()
        let window = NSWindow(
            contentRect: screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        // 不接受键盘焦点，避免抢走用户正在做的输入；遮罩按钮仍可点击。
        window.acceptsMouseMovedEvents = true
        self.window = window
    }

    /// 所有屏幕的并集 frame（多显示器场景）。
    private static func screenUnionFrame() -> NSRect {
        let screens = NSScreen.screens
        guard let first = screens.first else {
            return NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        }
        return screens.dropFirst().reduce(first.frame) { union, screen in
            union.union(screen.frame)
        }
    }
}
