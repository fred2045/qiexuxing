import SwiftUI

/// 左下角预告卡片：进入「即将休息」窗口（默认最后 30 秒）时显示，给一个明确预期。
/// 三要素（HCI I4.06.1）：存在（要休息了）、长度（休息 5 分钟）、后果（到点全屏遮罩）。
/// 纯展示、不抢焦点、不接受点击（窗口层设置 ignoresMouseEvents = true）。
struct PreBreakToastView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let seconds = model.state.secondsUntilBreak
        let minutes = model.config.restDurationSeconds / 60

        VStack(alignment: .leading, spacing: 8) {
            // 品牌锚点：和遮罩/面板一致的左上角露出。
            HStack(spacing: 5) {
                Image(systemName: "wind")
                    .font(.system(size: 11, weight: .medium))
                Text("且徐行")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.tertiary)

            Text(String(
                format: String(localized: "%lld 秒后进入休息"),
                Int64(seconds)
            ))
            .font(MonoFont.system(size: 15, weight: .semibold))

            Text(String(
                format: String(localized: "休息 %lld 分钟 · 到点全屏遮罩"),
                Int64(minutes)
            ))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 216, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(.separator.opacity(0.5), lineWidth: 0.5)
        }
    }
}
