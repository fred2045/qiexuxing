import AppKit
import Combine
import QieXuXingCore
import SwiftUI

// MARK: - 生命周期代理 + 状态栏

/// 生命周期代理，并完全接管状态栏（NSStatusItem）。
/// 为什么不用 SwiftUI MenuBarExtra 的 label：菜单栏是 AppKit 宿主视图，SwiftUI 在
/// label 位置会覆盖 `.font` / `.monospacedDigit`，NSViewRepresentable 甚至不渲染——
/// 反复出现等宽失效、字符被挤掉、文字全消失。改用 AppKit 原生 NSStatusItem，
/// 图标与文字都用 NSStatusButton 原生属性设置，字体在 AppKit 层指定，100% 可控。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    /// 整个 app 唯一的协调器（原挂在 SwiftUI App 的 @StateObject 上，现移到这里统一持有）。
    let coordinator = AppCoordinator()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var stateCancellable: AnyCancellable?
    /// 全局鼠标监听：点击弹窗之外时关闭。LSUIElement app 永不激活，
    /// popover 的 .transient 自动关闭依赖激活态变化，在此失效，必须自己监听。
    private var outsideClickMonitor: Any?

    /// 系统正在关机/注销：此时必须放行退出，否则会卡住系统注销流程。
    private var isSystemPoweringOff = false

    /// Cmd+Q 拦截：休息期（含完成态）拒绝退出，保护强制休息与状态快照。
    /// 系统关机/注销、以及 App 自己发起的 quit/restart 不受此限。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isSystemPoweringOff {
            Diagnostics.lifecycle.notice("系统关机/注销，放行退出")
            return .terminateNow
        }
        if coordinator.allowTermination {
            Diagnostics.lifecycle.notice("App 主动退出/重启，放行")
            return .terminateNow
        }
        switch coordinator.model.state.phase {
        case .resting, .restCompleted:
            Diagnostics.lifecycle.notice("休息期拦截 Cmd+Q phase=\(String(describing: self.coordinator.model.state.phase), privacy: .public)")
            coordinator.showTerminationBlockedHint()
            return .terminateCancel
        case .working:
            Diagnostics.lifecycle.notice("工作态允许退出")
            return .terminateNow
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Diagnostics.lifecycle.notice("applicationDidFinishLaunching bundle=\(Bundle.main.bundlePath, privacy: .public)")
        // 菜单栏 app：隐藏 Dock 图标（LSUIElement 已在 Info.plist 配置，这里兜底）。
        NSApp.setActivationPolicy(.accessory)
        // 纯 AppKit 入口没有 SwiftUI 自动生成的菜单，必须自己装一份：
        // 至少要有「退出 ⌘Q」让 applicationShouldTerminate 能拦截，
        // 以及「编辑」菜单让设置页里的输入框支持 ⌘C/⌘V/⌘A。
        setupMainMenu()
        AppearanceManager.apply(AppearanceManager.current())
        setupStatusBar()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isSystemPoweringOff = true }
        }
    }

    /// 纯 AppKit 入口的隐藏主菜单（LSUIElement 不显示菜单栏，但快捷键依赖菜单项）。
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // 应用菜单：退出 ⌘Q（走 NSApp.terminate → applicationShouldTerminate 拦截逻辑）。
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: String(localized: "退出且徐行"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu

        // 编辑菜单：让设置页的备注输入框支持标准文本快捷键。
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: String(localized: "编辑"))
        editMenu.addItem(withTitle: String(localized: "撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: String(localized: "重做"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        let button = item.button
        button?.target = self
        button?.action = #selector(toggleMenu)
        button?.imagePosition = .imageLeading

        // 订阅状态：@Published state 每秒 tick 都会更新，桥接到状态栏按钮。
        stateCancellable = coordinator.model.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                self?.updateStatusBar(state)
            }
        updateStatusBar(coordinator.model.state)
    }

    /// 用 AppKit 原生属性刷新图标 + 倒计时。字体在 AppKit 层指定（monospacedDigitSystemFont），
    /// 不受任何 SwiftUI 菜单栏渲染管线干扰，数字严格等宽、宽度恒定。
    private func updateStatusBar(_ state: BreakState) {
        guard let button = statusItem?.button else { return }

        let iconName = state.phase == .working ? "statusbar-working" : "statusbar-resting"
        if let url = Bundle.main.url(forResource: iconName, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.isTemplate = true
            image.size = NSSize(width: 14, height: 14)
            button.image = image
        }

        let title: String
        switch state.phase {
        case .working:     title = Formatters.mmss(state.secondsUntilBreak)
        case .resting:     title = Formatters.mmss(state.restRemainingSeconds)
        case .restCompleted: title = "✓"
        }
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.labelColor,
        ])
    }

    /// 点击状态栏图标：弹出承载 MenuBarView 的 NSPopover（替代 MenuBarExtra 的下拉面板）。
    @objc private func toggleMenu() {
        guard let button = statusItem?.button else { return }
        // 休息期不允许打开面板：面板里的「退出/设置」会绕过强制休息。
        // 遮罩不盖菜单栏（要露出系统时钟），所以这里必须自己挡住。
        switch coordinator.model.state.phase {
        case .resting, .restCompleted:
            Diagnostics.lifecycle.notice("休息期拦截菜单栏面板 phase=\(String(describing: self.coordinator.model.state.phase), privacy: .public)")
            coordinator.showTerminationBlockedHint()
            return
        case .working:
            break
        }
        if popover?.isShown == true {
            closePopover()
            return
        }
        let popover = NSPopover()
        popover.contentViewController = NSHostingController(rootView: MenuBarView(
            model: coordinator.model,
            onOpenSettings: { [weak self] in self?.coordinator.openSettings() },
            onQuit: { [weak self] in self?.coordinator.quit() }
        ))
        popover.behavior = .transient
        popover.delegate = self
        popover.contentSize = NSSize(width: 240, height: 260)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        self.popover = popover
        installOutsideClickMonitor()
    }

    /// 关闭弹窗并移除监听（避免监听残留、重复触发）。
    private func closePopover() {
        removeOutsideClickMonitor()
        popover?.performClose(nil)
    }

    /// 监听全局点击：落在弹窗窗口之外即关闭。
    /// 用 global monitor 而非 local：弹窗是 LSUIElement app 的窗口，点击外部时
    /// 事件发往别的 app，只有 global monitor 能捕获。回调切回主线程执行关闭。
    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            // 屏幕坐标在回调里读；状态访问切回主线程（AppDelegate 是 @MainActor）。
            let loc = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.popover?.isShown == true else { return }
                // 点击状态栏图标本身：交给按钮的 toggle action 处理，避免"关闭又弹开"的竞态。
                if let button = self.statusItem?.button,
                   let win = button.window,
                   win.convertToScreen(button.frame).contains(loc) {
                    return
                }
                // 点击弹窗之外 → 关闭。
                let inPopover = self.popover?.contentViewController?.view.window?.frame.contains(loc) == true
                if !inPopover {
                    self.closePopover()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    // MARK: NSPopoverDelegate

    /// 弹窗被任何方式关闭（点外部 / 再次点图标 / Esc）都清理监听，避免残留。
    nonisolated func popoverDidClose(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.removeOutsideClickMonitor()
        }
    }
}

// MARK: - 协调器

/// 应用协调器：持有 model 与遮罩，连线阶段变化 → 遮罩显示/隐藏，管理设置窗口。
@MainActor
final class AppCoordinator: ObservableObject {
    let model = AppModel()
    let overlay = OverlayPresenter()
    private let preBreakToast = PreBreakToastPresenter()

    private var settingsWindow: NSWindow?
    private var toastCancellable: AnyCancellable?

    /// 退出放行：只由 App 自己发起的 quit()/restart() 置位，让 applicationShouldTerminate 放行。
    /// 默认 false —— Cmd+Q 不经过这里，因此休息期会被拦截。
    var allowTermination = false

    /// 休息期 Cmd+Q 被拒时，在遮罩上显示短暂提示（不弹系统弹窗，避免被遮罩盖住）。
    func showTerminationBlockedHint() {
        model.flashTerminationHint()
    }

    init() {
        // 提前提醒窗口（工作区间最后 30 秒 / 时段开始前 30 秒）→ 左下角预告卡片。
        // 用 prebreak 是否为 nil 的边沿驱动，removeDuplicates 避免每秒重复 show/hide；
        // 卡片内每秒变化的秒数由 @ObservedObject 直接读 model.prebreak 刷新。
        toastCancellable = model.$prebreak
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] approaching in
                guard let self else { return }
                if approaching { self.preBreakToast.show(model: self.model) }
                else { self.preBreakToast.hide() }
            }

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
        // 恢复快照后若正处休息阶段，立即补上遮罩。
        switch model.state.phase {
        case .resting, .restCompleted:
            overlay.show(content: BreakOverlayView(model: model))
        case .working:
            break
        }

        // 语言切换确认后由设置页发通知，这里统一落盘 + 重启。
        NotificationCenter.default.addObserver(
            forName: .requestAppRestart, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.restart() }
        }

        // 心跳必须在 App 启动时就跑，不能挂在菜单面板的 .task 上——
        // MenuBarExtra 的 content 是懒创建的，面板没打开过时定时器根本不存在。
        model.start()
    }

    // MARK: 设置窗口（手动管理，避免启动时自动弹出）

    func openSettings() {
        switch model.state.phase {
        case .resting, .restCompleted:
            showTerminationBlockedHint()
            return
        case .working:
            break
        }
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 660),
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
        // 菜单栏的「退出」不能绕过休息期拦截，和 Cmd+Q 同一套规则。
        switch model.state.phase {
        case .resting, .restCompleted:
            showTerminationBlockedHint()
            return
        case .working:
            break
        }
        Diagnostics.lifecycle.notice("用户退出 → {\(Diagnostics.summary(self.model.state), privacy: .public)}")
        model.persistState()
        model.stop()
        allowTermination = true
        NSApp.terminate(nil)
    }

    /// 切换语言等需要重启的场景：先落盘进度，再退出并拉起新进程。
    func restart() {
        Diagnostics.lifecycle.notice("请求重启应用（语言切换等）")
        model.persistState()
        model.stop()
        allowTermination = true

        // 先起一个独立 shell 延迟拉起，再退出自己——避免新进程在旧进程
        // 完全退出前启动。open -a 接收的是 .app bundle 路径。
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; open -a \"$1\"", "sh", Bundle.main.bundleURL.path]
        do {
            try task.run()
        } catch {
            Diagnostics.lifecycle.error("重启拉起失败 error=\(String(describing: error), privacy: .public)")
        }

        NSApp.terminate(nil)
    }
}

// MARK: - App 入口

/// 纯 AppKit 入口。
///
/// 之前用 SwiftUI `App` + 空 `Settings { EmptyView() }` 只是为满足 SwiftUI
/// 必须声明 Scene 的要求，但空 Settings 是唯一 scene 时会被系统在启动时自动
/// 弹成一个空白设置窗口（标题“且徐行”设置），移除 ⌘, 命令也拦不住。
/// 改用 AppKit 生命周期后不再有这个占位窗口，状态栏/遮罩/设置窗口全部照旧由
/// AppDelegate + AppCoordinator 手动管理。
@main
enum QieXuXingApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
