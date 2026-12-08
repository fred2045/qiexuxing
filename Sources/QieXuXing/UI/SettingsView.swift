import AppKit
import QieXuXingCore
import ServiceManagement
import SwiftUI

/// 设置页：独立窗口，唯一允许较多文字的地方（用户主动、冷静时打开）。
struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Self.timeSection(model: model)
                Divider()
                Self.idleSection(model: model)
                Divider()
                Self.frictionSection(model: model)
                Divider()
                Self.scheduleSection(model: model)
                Divider()
                Self.generalSection()
            }
            .padding(24)
        }
        .frame(width: 460)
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
                        Text(option.label).tag(option.seconds)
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
                    ForEach(0...6, id: \.self) { Text("\($0) 次").tag($0) }
                }
                Picker("禁点时长", selection: Binding(
                    get: { model.config.friction.buttonDelaySeconds },
                    set: { model.config.friction.buttonDelaySeconds = $0; model.applyConfig() }
                )) {
                    ForEach(BreakConfig.buttonDelayOptions, id: \.seconds) { option in
                        Text(option.label).tag(option.seconds)
                    }
                }
                Text("跳过与推迟互斥；连续工作封顶 90 分钟。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private static func scheduleSection(model: AppModel) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("启用时段强制", isOn: Binding(
                    get: { model.config.scheduleEnabled },
                    set: { model.config.scheduleEnabled = $0; model.applyConfig() }
                ))

                ForEach(Array(model.config.scheduleWindows.indices), id: \.self) { index in
                    scheduleRow(model: model, index: index)
                }

                Button {
                    model.config.scheduleWindows.append(TimeWindow(label: "午休"))
                    model.applyConfig()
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
            Text("时段强制（午休 / 夜间）")
        }
    }

    /// 单行时段编辑。用 index 直接改 config 数组元素，避免 ForEach $binding 的包装歧义。
    private static func scheduleRow(model: AppModel, index: Int) -> some View {
        let window = model.config.scheduleWindows[index]
        return HStack(spacing: 8) {
            Image(systemName: window.isEnabled ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(window.isEnabled ? Color.accentColor : Color.secondary)
                .onTapGesture {
                    model.config.scheduleWindows[index].isEnabled.toggle()
                    model.applyConfig()
                }
            TextField("名称", value: Binding(
                get: { model.config.scheduleWindows[index].label },
                set: { model.config.scheduleWindows[index].label = $0; model.applyConfig() }
            ), formatter: LabelFormatter.shared)
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
            TimePicker(
                hour: Binding(
                    get: { model.config.scheduleWindows[index].startHour },
                    set: { model.config.scheduleWindows[index].startHour = $0; model.applyConfig() }
                ),
                minute: Binding(
                    get: { model.config.scheduleWindows[index].startMinute },
                    set: { model.config.scheduleWindows[index].startMinute = $0; model.applyConfig() }
                )
            )
            Text("—").foregroundStyle(.secondary)
            TimePicker(
                hour: Binding(
                    get: { model.config.scheduleWindows[index].endHour },
                    set: { model.config.scheduleWindows[index].endHour = $0; model.applyConfig() }
                ),
                minute: Binding(
                    get: { model.config.scheduleWindows[index].endMinute },
                    set: { model.config.scheduleWindows[index].endMinute = $0; model.applyConfig() }
                )
            )
            Button {
                model.config.scheduleWindows.remove(at: index)
                model.applyConfig()
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
        }
    }

    private static func generalSection() -> some View {
        GroupBox("通用") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("外观", selection: .constant(0)) {
                    Text("跟随系统").tag(0)
                }
                .disabled(true)

                Picker("语言", selection: .constant(0)) {
                    Text("跟随系统（简体 / 繁体 / English）").tag(0)
                }
                .disabled(true)

                LaunchAtLoginToggle()
            }
            .padding(.vertical, 4)
        }
    }
}

/// String -> String 的 formatter，供 TextField(value:) 使用。
private final class LabelFormatter: Formatter {
    static let shared = LabelFormatter()
    override func string(for obj: Any?) -> String? { obj as? String }
    override func getObjectValue(
        _ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
        for string: String,
        errorDescription error: AutoreleasingUnsafeMutablePointer<NSString?>?
    ) -> Bool {
        obj?.pointee = string as AnyObject
        return true
    }
}

/// 时段起止时间选择器（时:分两个下拉）。
private struct TimePicker: View {
    @Binding var hour: Int
    @Binding var minute: Int

    var body: some View {
        HStack(spacing: 2) {
            Picker("", selection: $hour) {
                ForEach(0..<24, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
            }
            .frame(width: 44)
            Text(":").foregroundStyle(.secondary)
            Picker("", selection: $minute) {
                ForEach(0..<12, id: \.self) { Text(String(format: "%02d", $0 * 5)).tag($0 * 5) }
            }
            .frame(width: 44)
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
            .onChange(of: enabled) { newValue in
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
