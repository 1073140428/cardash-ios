import SwiftUI

/// 近 7 日行驶时间卡片：折线 + 渐变面积 + 数值标签 + 虚线网格（与「近 7 日里程」同款样式）
struct WeekTimeCard: View {
    let days: [DayKm]
    let totalSec: Int
    let avgSec: Int

    private let teal = Color(hex: "2BD3AE")
    private let tealSoft = Color(hex: "8CEBD9")

    /// 每天分钟数
    private func mins(_ d: DayKm) -> Double { Double(d.sec) / 60.0 }

    /// 纵轴上限：按 30 分钟取整，至少 30 分钟
    private var maxValue: Double {
        let m = days.map { mins($0) }.max() ?? 0
        if m <= 0 { return 30 }
        return max(30, (m / 30).rounded(.up) * 30)
    }

    var body: some View {
        SoftCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("近 7 日行驶时间")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Theme.ink)
                    Spacer()
                    Text("共 \(durCN(totalSec))")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundColor(Theme.sub)
                }

                HStack(spacing: 14) {
                    legendItem(color: teal, dashed: false, text: "每日时长")
                    legendItem(color: tealSoft, dashed: true, text: "日均 \(durCN(avgSec))")
                }

                if days.isEmpty {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.sub.opacity(0.06))
                        .frame(height: 150)
                        .overlay(ProgressView().scaleEffect(0.8))
                } else {
                    GeometryReader { geo in
                        chart(size: geo.size)
                    }
                    .frame(height: 150)
                }

                HStack(spacing: 0) {
                    ForEach(days) { d in
                        Text(d.isToday ? "今天" : d.md.suffix(2).description)
                            .font(.system(size: 10, weight: d.isToday ? .semibold : .regular))
                            .foregroundColor(d.isToday ? teal : Theme.sub)
                            .frame(maxWidth: .infinity)
                    }
                }

                if totalSec <= 0 {
                    Text("近 7 天还没有行程记录")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.sub)
                }
            }
        }
    }

    private func legendItem(color: Color, dashed: Bool, text: String) -> some View {
        HStack(spacing: 5) {
            if dashed {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(color).frame(width: 5, height: 1.6)
                    }
                }
            } else {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(text).font(.system(size: 11)).foregroundColor(Theme.sub)
        }
    }

    private func chart(size: CGSize) -> some View {
        let leftInset: CGFloat = 30
        let padTop: CGFloat = 20
        let padBottom: CGFloat = 4
        let w = max(1, size.width - leftInset)
        let usableH = max(1, size.height - padTop - padBottom)
        let n = max(days.count, 1)
        let stepX = n > 1 ? w / CGFloat(n - 1) : w / 2
        let maxV = maxValue
        let avgMin = Double(avgSec) / 60.0

        func point(_ i: Int) -> CGPoint {
            let v = days.indices.contains(i) ? mins(days[i]) : 0
            let x = leftInset + (n > 1 ? CGFloat(i) * stepX : w / 2)
            let y = padTop + usableH * (1 - CGFloat(v / maxV))
            return CGPoint(x: x, y: y)
        }

        return ZStack(alignment: .topLeading) {
            // 横向虚线网格 + 左侧刻度（分钟）
            ForEach(0..<3, id: \.self) { row in
                let v = maxV * Double(2 - row) / 2
                let y = padTop + usableH * (1 - CGFloat(v / maxV))
                Path { p in
                    p.move(to: CGPoint(x: leftInset, y: y))
                    p.addLine(to: CGPoint(x: leftInset + w, y: y))
                }
                .stroke(Theme.sub.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 5]))

                Text(axisText(v))
                    .font(.system(size: 9))
                    .foregroundColor(Theme.sub.opacity(0.85))
                    .position(x: leftInset - 14, y: y)
            }

            // 日均虚线
            if avgMin > 0 {
                let y = padTop + usableH * (1 - CGFloat(min(avgMin, maxV) / maxV))
                Path { p in
                    p.move(to: CGPoint(x: leftInset, y: y))
                    p.addLine(to: CGPoint(x: leftInset + w, y: y))
                }
                .stroke(tealSoft, style: StrokeStyle(lineWidth: 1.4, dash: [5, 4]))
            }

            // 面积渐变
            Path { p in
                p.move(to: CGPoint(x: point(0).x, y: padTop + usableH))
                for i in 0..<n { p.addLine(to: point(i)) }
                p.addLine(to: CGPoint(x: point(n - 1).x, y: padTop + usableH))
                p.closeSubpath()
            }
            .fill(LinearGradient(colors: [teal.opacity(0.34), teal.opacity(0.02)],
                                 startPoint: .top, endPoint: .bottom))

            // 折线
            Path { p in
                p.move(to: point(0))
                for i in 1..<n { p.addLine(to: point(i)) }
            }
            .stroke(teal, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))

            // 数据点 + 数值标签
            ForEach(0..<n, id: \.self) { i in
                let pt = point(i)
                Circle()
                    .fill(Theme.card)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(teal, lineWidth: 2))
                    .position(pt)

                let m = days.indices.contains(i) ? mins(days[i]) : 0
                if m > 0 {
                    Text(shortLabel(m))
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundColor(Theme.ink)
                        .position(x: pt.x, y: max(8, pt.y - 12))
                }
            }
        }
    }

    /// 纵轴刻度：90 分钟以上用 h，否则用分钟
    private func axisText(_ v: Double) -> String {
        let i = Int(v.rounded())
        return i >= 60 ? "\(i / 60)h" : "\(i)"
    }

    /// 数据点标签：不足 1 小时显示分钟，否则 1.5h
    private func shortLabel(_ v: Double) -> String {
        if v >= 60 { return String(format: "%.1fh", v / 60) }
        return "\(Int(v.rounded()))"
    }

    /// 中文时长：2 小时 15 分 / 45 分钟
    private func durCN(_ sec: Int) -> String {
        if sec <= 0 { return "0 分钟" }
        let m = sec / 60
        if m < 60 { return "\(m) 分钟" }
        let h = m / 60, mm = m % 60
        return mm == 0 ? "\(h) 小时" : "\(h) 小时 \(mm) 分"
    }
}
