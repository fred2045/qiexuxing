import AppKit
import SwiftUI

/// 全屏遮罩窗口管理。系统服务层，负责创建/显示/隐藏覆盖所有屏幕的遮罩。
///
/// 关键窗口属性（对应需求"强提醒"）：
/// - level = .screenSaver：盖住几乎所有窗口层级。
/// - collectionBehavior 含 .canJoinAllSpaces + .fullScreenAuxiliary：跨所有 Space，
///   且能出现在别的 App 的全屏 Space 之上（这是"盖住全屏 App"的关键）。
///
/// 多显示器：为**每个屏幕**各建一个遮罩窗口，覆盖各自屏幕的 frame，
/// 内容在每个窗口内居中。不能把所有屏幕 frame 做 union 成一个巨型窗口——
/// 那会跨过屏幕间空隙、坐标系含负值，导致内容偏向一侧（用户实机反馈）。
/// 遮罩窗口：静默消费键盘事件，消除"叮叮叮"的无效操作提示音。
///
/// 遮罩是 .screenSaver 级别的 key window，按键若沿响应链落到 NSResponder 的默认
/// keyDown 会触发 NSBeep（实机反馈）。不调用 super 即可吞掉，且不影响两件事：
/// 1. IdleMonitor 读的是系统级 CGEventSource 空闲计时器，与事件是否被消费无关，
///    所以完成态仍能凭键盘活动结束休息；
/// 2. resting 态按钮的键盘操作由 NSButton 先处理，不会走到这里。
private final class BreakOverlayWindow: NSWindow {
    override func keyDown(with event: NSEvent) {
        // 故意留空：NSWindow/NSResponder 默认 keyDown 会 beep。
    }

    /// Cmd+W 走菜单命令 → performClose(_:)，不经过 keyDown。
    /// borderless 窗口没有 close button，系统按 Apple 文档会发 alert sound 但不关窗；
    /// 这里覆盖它直接留空，消除那声无意义的提示音。
    override func performClose(_ sender: Any?) {}

    /// 兜底：任何路径尝试关窗都不允许（遮罩只能由 OverlayPresenter.hide() 收起）。
    func windowShouldClose(_ sender: NSWindow) -> Bool { false }
}

@MainActor
final class OverlayPresenter {

    /// 每个屏幕一个遮罩窗口。
    private var windows: [NSWindow] = []

    /// 遮罩是否应当显示（用于屏幕参数变化/唤醒后重建）。
    private var isShowing = false
    /// 类型擦除后的内容，供屏幕变化重建时复用。
    private var storedContent: AnyView?
    /// 上次建窗时的屏幕快照（displayID / frame / visibleFrame / 主屏标记）。
    private var screenSignature: [String] = []
    private var screenObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var wakeRefreshTask: Task<Void, Never>?

    init() {
        // 外接显示器休眠/唤醒或热插拔时，NSScreen.screens 的时机与个数都会变：
        // 若建窗当下外接屏尚未上线，之后不会自动补窗 → 该屏可操作、绕过遮罩。
        // 监听屏幕参数变化并重建/重排遮罩；唤醒后再延迟复查一次（外接屏常晚几秒恢复）。
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAfterScreenChange(reason: "screenParameters") }
        }
        wakeObserver = NotificationCenter.default.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.wakeRefreshTask?.cancel()
                self?.wakeRefreshTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { return }
                    self?.refreshAfterScreenChange(reason: "didWake+2s")
                }
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let wakeObserver { NotificationCenter.default.removeObserver(wakeObserver) }
        wakeRefreshTask?.cancel()
    }

    /// 显示遮罩，内容由 SwiftUI view 提供。为每个屏幕各建一个窗口并居中内容。
    func show<Content: View>(content: Content) {
        let erased = AnyView(content)
        isShowing = true
        storedContent = erased
        present(erased, reason: "show")
    }

    /// 隐藏遮罩。
    func hide() {
        let count = windows.count
        isShowing = false
        storedContent = nil
        closeAll()
        if count > 0 {
            Diagnostics.ui.notice("遮罩隐藏 windows=\(count, privacy: .public)")
        }
    }

    /// 屏幕参数变化或系统唤醒后：屏幕集合/尺寸变了就重建，否则把现有窗口重新置顶。
    private func refreshAfterScreenChange(reason: String) {
        guard isShowing, let content = storedContent else { return }
        let current = Self.signature(of: NSScreen.screens)
        if current != screenSignature {
            let line = "遮罩屏幕刷新 reason=\(reason) 屏幕参数变化 → 重建 " +
                       "before=[\(screenSignature.joined(separator: "; "))] " +
                       "after=[\(current.joined(separator: "; "))]"
            Diagnostics.ui.notice("\(line, privacy: .public)")
            present(content, reason: reason)
        } else {
            let line = "遮罩屏幕刷新 reason=\(reason) 屏幕未变 → 重新置顶 " +
                       "screens=[\(current.joined(separator: "; "))]"
            Diagnostics.ui.notice("\(line, privacy: .public)")
            for window in windows {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func present(_ content: AnyView, reason: String) {
        // 先清理旧的（屏幕热插拔/分辨率变化时重建）。
        closeAll()

        let screens = NSScreen.screens
        screenSignature = Self.signature(of: screens)
        let header = "遮罩显示 reason=\(reason) screens=\(screens.count)"
        Diagnostics.ui.notice("\(header, privacy: .public)")

        // 极端情况：没有任何屏幕（几乎不可能），退化为一个主屏幕。
        guard !screens.isEmpty else {
            Diagnostics.ui.error("遮罩显示：NSScreen.screens 为空，退化为单主屏窗口")
            let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let window = createWindow(on: Self.overlayFrame(from: frame, screen: NSScreen.main), content: content)
            let fallback = "遮罩窗口[fallback] \(Self.describe(window))"
            Diagnostics.ui.notice("\(fallback, privacy: .public)")
            return
        }

        for (index, screen) in screens.enumerated() {
            // 让出菜单栏：遮罩顶部止于菜单栏下沿，系统时钟/其他 App 的菜单保持可见。
            let frame = Self.overlayFrame(from: screen.frame, screen: screen)
            let window = createWindow(on: frame, content: content)
            let line = "遮罩窗口[\(index)] \(Self.describe(screen, overlayFrame: frame, window: window))"
            Diagnostics.ui.notice("\(line, privacy: .public)")
        }

        let done = "遮罩显示完成 reason=\(reason) windows=\(self.windows.count)"
        Diagnostics.ui.notice("\(done, privacy: .public)")

        NSApp.activate(ignoringOtherApps: true)
        for window in windows {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private static func signature(of screens: [NSScreen]) -> [String] {
        screens.map { screen in
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return "id=\(id?.uint32Value ?? 0) main=\(screen == NSScreen.main) " +
                   "frame=\(NSStringFromRect(screen.frame)) visible=\(NSStringFromRect(screen.visibleFrame))"
        }
    }

    private static func describe(_ screen: NSScreen, overlayFrame: NSRect, window: NSWindow) -> String {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return "displayID=\(id?.uint32Value ?? 0) " +
               "name=\(screen.localizedName) " +
               "main=\(screen == NSScreen.main) " +
               "screenFrame=\(NSStringFromRect(screen.frame)) " +
               "visibleFrame=\(NSStringFromRect(screen.visibleFrame)) " +
               "overlayFrame=\(NSStringFromRect(overlayFrame)) " +
               describe(window)
    }

    private static func describe(_ window: NSWindow) -> String {
        let assigned = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return "windowNumber=\(window.windowNumber) " +
               "windowFrame=\(NSStringFromRect(window.frame)) " +
               "assignedScreen=\(assigned?.uint32Value ?? 0) " +
               "level=\(window.level.rawValue) " +
               "collectionBehavior=\(window.collectionBehavior.rawValue)"
    }

    /// 把屏幕 frame 裁掉顶部菜单栏那一条，得到遮罩实际覆盖区域。
    /// 菜单栏高度 = frame.maxY − visibleFrame.maxY（visibleFrame 已排除菜单栏与 Dock，
    /// 只取上边界差值即可，底部 Dock 区域仍由遮罩覆盖，保持强提醒）。
    /// 全屏 Space 下菜单栏自动隐藏，visibleFrame.maxY == frame.maxY，差值为 0，
    /// 遮罩自然铺满整屏——正是期望行为，无需特判。
    nonisolated private static func overlayFrame(from frame: NSRect, screen: NSScreen?) -> NSRect {
        guard let screen else { return frame }
        let menuBarHeight = max(0, frame.maxY - screen.visibleFrame.maxY)
        return NSRect(
            x: frame.minX,
            y: frame.minY,
            width: frame.width,
            height: frame.height - menuBarHeight
        )
    }

    private func createWindow<Content: View>(on frame: NSRect, content: Content) -> NSWindow {
        let window = BreakOverlayWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        // .stationary：不受 Exposé / Mission Control / 显示桌面影响，保持可见且不动。
        // 默认非普通窗口会按 transient 处理——会被 Exposé 隐藏，多指外划（显示桌面）
        // 就能把遮罩移开绕过强提醒。
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true

        // 内容居中：NSHostingView 尺寸与窗口一致，内部 VStack 居中撑满。
        let hosting = NSHostingView(rootView: content)
        window.contentView = hosting

        windows.append(window)
        return window
    }

    private func closeAll() {
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
    }
}
