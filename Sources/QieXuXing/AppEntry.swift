import AppKit
import QieXuXingCore
import SwiftUI

// MARK: - 生命周期代理

/// 在 app 启动完成时启动心跳定时器。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏 app：隐藏 Dock 图标（LSUIElement 已在 Info.plist 配置，这里兜底）。
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: - 协调器

/// 应用协调器：持有 model 与遮罩，连线阶段变化 → 遮罩显示/隐藏，管理设置窗口。
@MainActor
final class AppCoordinator: ObservableObject {
    let model = AppModel()
    let overlay = OverlayPresenter()

    private var settingsWindow: NSWindow?

    init() {
        // 阶段变化 → 显示/隐藏全屏遮罩
        model.onPhaseChanged = { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .resting, .restCompleted:
                self.overlay.show(content: BreakOverlayView(model: self.model))
            case .working:
                self.overlay.hide()
            }
        }
    }

    func start() { model.start() }

    // MARK: 设置窗口（手动管理，避免启动时自动弹出）

    func openSettings() {
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 470, height: 620),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = String(localized: "且徐行 · 设置")
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.center()
            window.isReleasedWhenClosed = false
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func quit() {
        model.stop()
        NSApp.terminate(nil)
    }
}

// MARK: - App 入口

@main
struct QieXuXingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = AppCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(
                model: coordinator.model,
                onOpenSettings: { coordinator.openSettings() },
                onQuit: { coordinator.quit() }
            )
            .task { @MainActor in
                coordinator.start()
            }
        } label: {
            Text(label(for: coordinator.model.state))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
        }
        .menuBarExtraStyle(.window)
    }

    /// 菜单栏文字：工作阶段显示"距休息"倒计时，休息阶段显示"休息剩余"。
    private func label(for state: BreakState) -> String {
        switch state.phase {
        case .working:
            return Formatters.mmss(state.secondsUntilBreak)
        case .resting:
            return Formatters.mmss(state.restRemainingSeconds)
        case .restCompleted:
            return "✓"
        }
    }
}
