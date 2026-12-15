import SwiftUI

/// 左下角预告卡片：进入「即将休息」窗口时显示，给一个明确预期。
/// 三要素（HCI I4.06.1）：存在（要休息了）、长度（休息多久 / 时段到几点）、
/// 后果（到点全屏遮罩）。纯展示、不抢焦点、不接受点击（窗口 ignoresMouseEvents）。
struct PreBreakToastView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let notice = model.prebreak

        VStack(alignment: .leading, spacing: 8) {
            // 品牌锚点：和遮罩/面板一致的左上角露出。
            HStack(spacing: 5) {
                Image(systemName: "wind")
                    .font(.system(size: 11, weight: .medium))
                Text("且徐行")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.tertiary)

            if let notice {
                Text(leadText(notice))
                    .font(MonoFont.system(size: 15, weight: .semibold))

                Text(detailText(notice))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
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

    /// 主行：时段预告为"距时段休息还有 N 秒"，工作区间为"N 秒后进入休息"。
    private func leadText(_ notice: PrebreakNotice) -> String {
        if notice.trigger == .schedule {
            return String(
                format: String(localized: "距时段休息还有 %lld 秒"),
                Int64(notice.seconds)
            )
        }
        return String(
            format: String(localized: "%lld 秒后进入休息"),
            Int64(notice.seconds)
        )
    }

    /// 副行：时段给结束时刻锚点（"到 13:00 结束"），工作区间给休息时长。
    private func detailText(_ notice: PrebreakNotice) -> String {
        if notice.trigger == .schedule {
            return String(
                format: String(localized: "到 %@ 结束 · 到点全屏遮罩"),
                notice.endTimeText
            )
        }
        return String(
            format: String(localized: "休息 %lld 分钟 · 到点全屏遮罩"),
            Int64(notice.restSeconds / 60)
        )
    }
}
