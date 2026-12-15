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
/// 每个屏幕各弹一张卡片（与全屏遮罩一致）——用户可能在任意一块屏上工作，
/// 只弹鼠标所在屏会漏看。卡片定位在各屏 visibleFrame 左下角，避开 Dock。
@MainActor
final class PreBreakToastPresenter {
    /// 每屏一个面板，顺序与 NSScreen.screens 对应。
    private var panels: [NSPanel] = []

    func show(model: AppModel) {
        if panels.isEmpty {
            let screens = NSScreen.screens.isEmpty ? [NSScreen.main].compactMap { $0 } : NSScreen.screens
            for screen in screens {
                panels.append(makePanel(model: model, on: screen))
            }
        }

        for (index, panel) in panels.enumerated() {
            guard index < NSScreen.screens.count else { continue }
            let f = NSScreen.screens[index].visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.minX + 16, y: f.minY + 16))
            panel.orderFront(nil)   // 不用 makeKey：绝不抢当前 App 的焦点
            // 直接置 1：启动早期 run loop 尚未稳定时 animator() 动画可能不执行，
            // 若只靠动画会把窗口永久留在 alpha=0（完全看不见）。预告以可靠显示优先。
            panel.alphaValue = 1
        }
    }

    private func makePanel(model: AppModel, on screen: NSScreen) -> NSPanel {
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
        // 与 PreBreakToastView 的 .frame(width: 320) + padding 对齐。
        panel.setContentSize(NSSize(width: 320, height: 128))

        let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.minX + 16, y: f.minY + 16))
        return panel
    }

    func hide() {
        let old = panels
        panels = []
        for panel in old {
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
}
