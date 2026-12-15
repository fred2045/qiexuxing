import AppKit
import SwiftUI

/// 左下角预告卡片专用面板：永不成为 key window、不接受鼠标、不抢焦点。
/// 这样提示出现时用户仍在原 App 里工作，键鼠事件完全不受影响。
/// 不调用 super.keyDown 是为了避免端口上的按钮声（NSResponder 默认会 beep）。
private final class PreBreakToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override func keyDown(with event: NSEvent) {}
}

/// 左下角预告卡片窗口管理：进入提前提醒窗口时淡入，离开时淡出。
/// 只显示在主屏（鼠标所在屏幕优先），与全屏遮罩的多屏策略不同——预告是周边提醒，
/// 不需要每个屏幕都弹一张卡片。
@MainActor
final class PreBreakToastPresenter {
    private var panel: NSPanel?

    func show(model: AppModel) {
        if panel == nil {
            let panel = PreBreakToastPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = true
            panel.alphaValue = 0

            let hosting = NSHostingController(rootView: PreBreakToastView(model: model))
            panel.contentViewController = hosting
            panel.setContentSize(NSSize(width: 216, height: 92))
            self.panel = panel
        }

        guard let panel else { return }
        // 用 visibleFrame 定位：左下角落在 Dock 上方，不覆盖 Dock。
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        if let screen {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.minX + 16, y: f.minY + 16))
        }

        panel.orderFront(nil)   // 不用 makeKey：绝不抢当前 App 的焦点
        // 直接置 1：启动早期 run loop 尚未稳定时 animator() 动画可能不执行，
        // 若只靠动画会把窗口永久留在 alpha=0（完全看不见）。预告卡片以可靠显示优先。
        panel.alphaValue = 1
    }

    func hide() {
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                panel.orderOut(nil)
                panel.contentViewController = nil
            }
        })
    }
}

