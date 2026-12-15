import AppKit
import QieXuXingCore
import ServiceManagement
import SwiftUI

/// 设置页：独立窗口，唯一允许较多文字的地方（用户主动、冷静时打开）。
struct SettingsView: View {
    @ObservedObject var model: AppModel
    /// 语言切换后请求重启（由协调器负责落盘 + 拉起新进程）。
    var onRequestRestart: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Self.timeSection(model: model)
                Divider()
                Self.idleSection(model: model)
                Divider()
                Self.frictionSection(model: model)
                Divider()
                scheduleSection()
                Divider()
                generalSection()
            }
            .padding(24)
        }
        .frame(width: 540)
    }

    // 说明：以下 section 用 static 函数 + 普通 AppModel 参数，避免 @ObservedObject
    // 在 body 外计算属性里访问 @Published 成员时被解析成 Binding 的问题。

    private static func timeSection(model: AppModel) -> some View {
        GroupBox("时间") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("工作区间", selection: Binding(
                    get: { model.config.workIntervalSeconds },
                    set: { model.config.workIntervalSeconds = $0; model.applyConfig() }
                )) {
                    Text("25 分钟").tag(25 * 60)
                    Text("45 分钟（一节课）").tag(45 * 60)
                    Text("50 分钟").tag(50 * 60)
                    Text("60 分钟").tag(60 * 60)
                }
                Picker("休息时长", selection: Binding(
                    get: { model.config.restDurationSeconds },
                    set: { model.config.restDurationSeconds = $0; model.applyConfig() }
                )) {
                    Text("3 分钟").tag(3 * 60)
                    Text("5 分钟").tag(5 * 60)
                    Text("10 分钟").tag(10 * 60)
                    Text("15 分钟").tag(15 * 60)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private static func idleSection(model: AppModel) -> some View {
        GroupBox("空闲判定") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("自然休息阈值", selection: Binding(
                    get: { model.config.naturalBreakSeconds },
                    set: { model.config.naturalBreakSeconds = $0; model.applyConfig() }
                )) {
                    ForEach(BreakConfig.naturalBreakOptions, id: \.seconds) { option in
                        Text(LocalizedStringKey(option.label)).tag(option.seconds)
                    }
                }
                Text("离开键鼠超过此时间，判定已休息，重新计时。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private static func frictionSection(model: AppModel) -> some View {
        GroupBox("摩擦") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("跳过次数", selection: Binding(
                    get: { model.config.friction.skipLimit },
                    set: { model.config.friction.skipLimit = $0; model.applyConfig() }
                )) {
                    Text("0").tag(0)
                    Text("1").tag(1)
                }
                Picker("推迟次数", selection: Binding(
                    get: { model.config.friction.postponeLimit },
                    set: { model.config.friction.postponeLimit = $0; model.applyConfig() }
                )) {
                    ForEach(0...6, id: \.self) {
                        Text(String(format: String(localized: "%lld 次"), $0)).tag($0)
                    }
                }
                Picker("禁点时长", selection: Binding(
                    get: { model.config.friction.buttonDelaySeconds },
                    set: { model.config.friction.buttonDelaySeconds = $0; model.applyConfig() }
                )) {
                    ForEach(BreakConfig.buttonDelayOptions, id: \.seconds) { option in
                        Text(LocalizedStringKey(option.label)).tag(option.seconds)
                    }
                }
                Text(String(format: String(localized: "跳过与推迟互斥；连续工作封顶 %lld 分钟（2 倍工作区间）。"), model.config.maxContinuousWorkSeconds / 60))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private func scheduleSection() -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("启用时段强制", isOn: Binding(
                    get: { model.config.scheduleEnabled },
                    set: { model.config.scheduleEnabled = $0; model.persistConfig() }
                ))

                // $model.config.scheduleWindows 给出 Binding<[TimeWindow]>，
                // ForEach 逐元素传 Binding<TimeWindow>，子视图内 $window.xxx 直接回写，
                // 不再用 index 快照 + 手工 Binding(get:set:)。
                ForEach($model.config.scheduleWindows) { $window in
                    ScheduleRow(
                        window: $window,
                        onDelete: { id in
                            model.config.scheduleWindows.removeAll { $0.id == id }
                            model.persistConfig()
                        },
                        onChanged: { model.persistConfig() }
                    )
                }

                Button {
                    model.config.scheduleWindows.append(TimeWindow())
                    model.persistConfig()
                } label: {
                    Label("添加时段", systemImage: "plus")
                }
                .buttonStyle(.borderless)

                Text("时段内不弹跳过，只能推迟 2 次；跨零点如 23:00—07:00。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } label: {
            Text("时段强制")
        }
    }

    private func generalSection() -> some View {
        GroupBox("通用") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("外观", selection: Binding(
                    get: { AppearanceManager.current() },
                    set: { AppearanceManager.set($0) }
                )) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0) }
                }

                Picker("语言", selection: Binding(
                    get: { LanguageManager.current() },
                    set: { newLanguage in
                        LanguageManager.set(newLanguage)
                        Self.askRestartForLanguage()
                    }
                )) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                Text("语言切换需重启应用后生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                LaunchAtLoginToggle()
            }
            .padding(.vertical, 4)
        }
    }

    /// 语言切换后弹框询问是否立即重启；确认则回调协调器（会先落盘进度）。
    private static func askRestartForLanguage() {
        let alert = NSAlert()
        alert.messageText = String(localized: "语言已更改")
        alert.informativeText = String(localized: "需要重启应用才能生效。当前工作进度会保留，是否现在重启？")
        alert.addButton(withTitle: String(localized: "立即重启"))
        alert.addButton(withTitle: String(localized: "稍后手动重启"))
        alert.alertStyle = .informational
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            // 延迟到下一个 runloop，避免 Picker 的 binding 回写在 alert 模态期间被打断。
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .requestAppRestart, object: nil)
            }
        }
    }
}

/// 单行时段编辑：直接绑定 TimeWindow，值改动即时回写 config 并持久化。
private struct ScheduleRow: View {
    @Binding var window: TimeWindow
    let onDelete: (UUID) -> Void
    let onChanged: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: window.isEnabled ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(window.isEnabled ? Color.accentColor : Color.secondary)
                .onTapGesture {
                    window.isEnabled.toggle()
                    onChanged()
                }
            TimePicker(hour: $window.startHour, minute: $window.startMinute, onChange: onChanged)
            Text("—").foregroundStyle(.secondary)
            TimePicker(hour: $window.endHour, minute: $window.endMinute, onChange: onChanged)
            // 名称不是必需的：行末留一个可选备注框，默认空，不预设"午休"。
            TextField("备注", text: $window.label)
                .textFieldStyle(.roundedBorder)
                .frame(width: 88)
                .onChange(of: window.label) { _, _ in onChanged() }
            Button {
                onDelete(window.id)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
        }
    }
}

/// 时段起止时间选择器（时:分两个下拉）。给足宽度，避免显示成 "..."。
private struct TimePicker: View {
    @Binding var hour: Int
    @Binding var minute: Int
    let onChange: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Picker("", selection: Binding(
                get: { hour },
                set: { hour = $0; onChange() }
            )) {
                ForEach(0..<24, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
            }
            .frame(width: 56)

            Text(":").foregroundStyle(.secondary)

            Picker("", selection: Binding(
                get: { minute },
                set: { minute = $0; onChange() }
            )) {
                ForEach(0..<12, id: \.self) { Text(String(format: "%02d", $0 * 5)).tag($0 * 5) }
            }
            .frame(width: 56)
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }
}

/// 登录时启动开关（SMAppService，macOS 13+）。
private struct LaunchAtLoginToggle: View {
    @State private var enabled = SMAppService.mainApp.status == .enabled

    var body: some View {
        Toggle("登录时启动", isOn: $enabled)
            .onChange(of: enabled) { _, newValue in
                do {
                    if newValue {
                        try SMAppService.mainApp.register()
                    } else {
                        try SMAppService.mainApp.unregister()
                    }
                } catch {
                    enabled = !newValue  // 回滚
                }
            }
    }
}
