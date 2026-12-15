import SwiftUI

/// 左下角预告卡片：进入「即将休息」窗口时显示，给一个明确预期。
/// 三要素（HCI I4.06.1）：存在（要休息了）、长度（休息多久 / 时段到几点）、
/// 后果（到点全屏遮罩）。纯展示、不抢焦点、不接受点击（窗口 ignoresMouseEvents）。
struct PreBreakToastView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let notice = model.prebreak

        VStack(alignment: .leading, spacing: 11) {
            // 品牌锚点：和遮罩/面板一致的左上角露出。
            HStack(spacing: 6) {
                Image(systemName: "wind")
                    .font(.system(size: 13, weight: .medium))
                Text("且徐行")
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.tertiary)

            if let notice {
                Text(leadText(notice))
                    .font(MonoFont.system(size: 20, weight: .semibold))

                // 预告窗口进度：剩余越少条越短，一眼看出还有多久弹遮罩。
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.12))
                        Capsule()
                            .fill(Color.primary.opacity(0.72))
                            .frame(width: geo.size.width * progress(notice))
                    }
                }
                .frame(height: 5)

                Text(detailText(notice))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(width: 320, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator.opacity(0.5), lineWidth: 0.5)
        }
    }

    /// 预告窗口的剩余比例（0...1），驱动进度条长度。
    private func progress(_ notice: PrebreakNotice) -> CGFloat {
        guard notice.totalSeconds > 0 else { return 0 }
        return min(1, max(0, CGFloat(notice.seconds) / CGFloat(notice.totalSeconds)))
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
