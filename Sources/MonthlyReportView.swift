import SwiftUI

/// 月度报告：深色卡片按月份倒序，3×2 指标网格（数值在上、标签在下）
struct MonthlyReportView: View {
    @EnvironmentObject var store: CarStore
    @Environment(\.presentationMode) private var presentationMode
    @Environment(\.colorScheme) private var scheme

    private var bg: LinearGradient {
        if scheme == .dark {
            return LinearGradient(colors: [Color(hex: "#2A333D"), Color(hex: "#171C22"), Color(hex: "#0E1115")],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: [Theme.bgTop, Theme.bgMid, Theme.bgEnd],
                              startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()

            VStack(spacing: 0) {
                // 导航条：返回箭头 + 居中标题
                ZStack {
                    Text("月度报告")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(Theme.ink)
                    HStack {
                        Button {
                            presentationMode.wrappedValue.dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundColor(Theme.ink)
                                .frame(width: 44, height: 44, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 4)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        if store.monthlyLoading && store.monthly.isEmpty {
                            ProgressView().padding(.top, 60).frame(maxWidth: .infinity)
                        } else if !store.monthlyError.isEmpty {
                            Text(store.monthlyError)
                                .font(.system(size: 13))
                                .foregroundColor(Theme.sub)
                                .padding(.top, 60)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(store.monthly) { m in
                                MonthBlock(stat: m)
                                    .padding(.bottom, 38)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                }
                .refreshable {
                    let job = Task { await store.loadMonthly() }
                    await job.value
                }
            }
        }
        .onAppear {
            Task { await store.loadMonthly() }
        }
    }
}

// MARK: - 单月块

private struct MonthBlock: View {
    let stat: MonthStat

    private var l100Text: String {
        guard let v = stat.l100 else { return "—" }
        return String(format: "%.1f", v)
    }
    private var l100Unit: String { stat.l100 == nil ? "" : "L/100km" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 月份标题（卡片外）
            HStack(alignment: .lastTextBaseline, spacing: 3) {
                Text(stat.monthNumber)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundColor(Theme.ink)
                Text("月")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(Theme.ink.opacity(0.9))
                if !stat.year.isEmpty {
                    Text(stat.year)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.sub)
                        .padding(.leading, 4)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                      spacing: 22) {
                MetricCell(value: l100Text, unit: l100Unit, label: "平均油耗")
                MetricCell(value: String(format: "%.0f", stat.avgSpeed), unit: "km/h", label: "平均速度")
                MetricCell(value: String(format: "%.0f", stat.maxSpeed), unit: "km/h", label: "最高速度")
                MetricCell(value: String(format: "%.1f", stat.hours), unit: "h", label: "行驶时长")
                MetricCell(value: String(stat.trips), unit: "", label: "出行次数")
                MetricCell(value: String(format: "%.0f", stat.km), unit: "km", label: "行驶里程")
            }
            .padding(.vertical, 22)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.card.opacity(0.94))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Theme.line.opacity(0.9), lineWidth: 1)
            )
        }
    }
}

// MARK: - 指标单元

private struct MetricCell: View {
    let value: String
    let unit: String
    let label: String

    var body: some View {
        VStack(spacing: 5) {
            HStack(alignment: .lastTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 22, weight: .regular, design: .rounded))
                    .foregroundColor(Theme.ink)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 12))
                        .foregroundColor(Theme.ink.opacity(0.75))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)

            Text(label)
                .font(.system(size: 13))
                .foregroundColor(Theme.sub)
                .lineLimit(1)
        }
    }
}
