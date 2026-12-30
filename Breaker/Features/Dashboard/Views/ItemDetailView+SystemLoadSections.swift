import AppKit
import Charts
import SwiftUI

extension ItemDetailView {
    /**
     負荷の詳細。主役は通知で、ここでは「どのアプリが・いつから」を指すことに絞る（利用者の判断）。
     汎用のプロセス一覧にはせず、今いちばん使っている数件と、原因のアプリがいつから全体を押し上げているかの1枚だけを見せる。
     Mac 全体の CPU はサイドバーの行とグラフの面にあるので、大きな数字では繰り返さない
     */
    struct SystemLoadSections: View {
        let load: SystemLoad
        let status: ItemStatus
        let isLocked: Bool
        let perform: (ItemAction) -> Void

        var body: some View {
            let findings = LoadCheck.findings(in: load, now: load.checkDate)
            let highlight = status.isAbnormal ? status : nil
            let culprit = load.culprit
            let sinceDate = culprit.flatMap { LoadCheck.sinceDate(of: $0, in: load.history) }

            // 見出しがメモリの問題なら、原因の行（スワップなど）と何がメモリを使っているかを CPU より先に見せる
            let isMemoryFirst = findings.first?.isMemoryProblem == true

            if isMemoryFirst {
                MacSections(load: load, findings: findings, highlight: highlight)
            }

            Section("Using the CPU") {
                ForEach(load.topConsumers, id: \.name) { consumer in
                    ConsumerRow(
                        consumer: consumer,
                        sinceDate: consumer.name == culprit ? sinceDate : nil,
                        highlight: consumer.name == culprit ? highlight : nil,
                        isMuted: load.mutedCPUConsumers.contains(consumer.name)
                    )
                    .contextMenu {
                        ItemActionMenuItems(actions: [load.muteAction(for: consumer)], perform: perform)
                            .disabled(isLocked)
                    }
                }
            }

            Section {
                LoadChart(load: load, culprit: culprit, sinceDate: sinceDate)
            } header: {
                Text("CPU History")
            } footer: {
                // 2行とも「正常」の節は CPU の原因を探す目の邪魔になるので、正常なときは1行の補足に畳む
                if load.isThermalAndMemoryNormal {
                    Text("Temperature and memory are normal.")
                        .font(.Base.regular)
                        .foregroundStyle(.secondary)
                }
            }

            if
                !load.isThermalAndMemoryNormal,
                !isMemoryFirst
            {
                MacSections(load: load, findings: findings, highlight: highlight)
            }
        }
    }

    /**
     温度とメモリ、メモリの問題のときはメモリを使っているアプリ。どちらかが正常でないときだけ行で見せる。
     CPU とメモリの両方に問題があれば、どちらの行も目立たせる
     */
    struct MacSections: View {
        let load: SystemLoad
        let findings: [LoadCheck.Finding]
        let highlight: ItemStatus?

        var body: some View {
            Section("Mac") {
                MetricRow(
                    title: "Temperature",
                    value: load.thermalState.title,
                    highlight: findings.contains(.thermalThrottling) ? highlight : nil
                )

                MetricRow(
                    title: "Memory Pressure",
                    value: load.memoryPressure.title,
                    highlight: findings.contains(.memoryShortage) ? highlight : nil
                )

                MetricRow(
                    title: "Swap Used",
                    value: SystemLoad.memoryText(load.memory.swapUsedBytes),
                    note: String(
                        localized: "Memory installed: \(SystemLoad.memoryText(load.memory.physicalBytes))",
                        comment: "Note under the swap used, e.g. Memory installed: 32 GB"
                    ),
                    highlight: findings.contains(.swapFilling) ? highlight : nil
                )

                if
                    let lastJetsamDate = load.memory.lastJetsamDate,
                    LoadCheck.hasRecentJetsam(load.memory, now: load.checkDate)
                {
                    MetricRow(
                        title: "Last Closed to Free Memory",
                        value: MonitoredItem.formatRunDate(lastJetsamDate, now: .now),
                        highlight: findings.contains(.processesTerminated) ? highlight : nil
                    )
                }
            }

            if !load.memoryConsumers.isEmpty {
                Section("Using the Memory") {
                    ForEach(load.topMemoryConsumers, id: \.name) { consumer in
                        MemoryConsumerRow(consumer: consumer)
                    }
                }
            }
        }
    }

    /// メモリを使っているアプリと、いつから開いているか。開いたまま忘れている古いものを見つけられるようにする
    struct MemoryConsumerRow: View {
        let consumer: SystemLoad.MemoryConsumer

        var body: some View {
            LabeledContent {
                Text(SystemLoad.memoryText(consumer.bytes))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .textSelection(.enabled)
            } label: {
                AppLabel(
                    name: consumer.name,
                    bundlePath: consumer.bundlePath,
                    detail: consumer.startDate.map { startDate in
                        String(
                            localized: "Open since \(MonitoredItem.formatRunDate(startDate, now: .now))",
                            comment: "When the app (or the oldest of its processes) was started, e.g. Open since Fri 9:30"
                        )
                    }
                )
            }
        }
    }

    /// アプリのアイコンと名前、今の CPU。原因のアプリには、通知を読んだ人が次に知りたい「いつから」を添える
    struct ConsumerRow: View {
        let consumer: SystemLoad.Consumer
        let sinceDate: Date?
        let highlight: ItemStatus?
        /// 知らせないアプリは、使っていても要確認にならない理由が分かるよう印を付ける
        let isMuted: Bool

        var body: some View {
            LabeledContent {
                HStack(spacing: Spacing.micro) {
                    if isMuted {
                        let title = String(localized: "CPU alerts muted", comment: "Tooltip and VoiceOver label of the mark on an app whose CPU alerts are muted")
                        Image(systemName: "bell.slash")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(title)
                            .help(title)
                    }

                    if let highlight {
                        StatusMark(status: highlight)
                    }

                    Text(SystemLoad.percentText(consumer.cpuPercent))
                        .foregroundStyle(highlight?.color ?? .secondary)
                        .monospacedDigit()
                }
            } label: {
                AppLabel(
                    name: consumer.name,
                    bundlePath: consumer.bundlePath,
                    detail: sinceDate.map { sinceDate in
                        String(
                            localized: "Since \(MonitoredItem.formatRunDate(sinceDate, now: .now))",
                            comment: "When the app started using a lot of CPU, e.g. Since Today 14:05"
                        )
                    }
                )
            }
        }
    }

    /// CPU とメモリの行で共通の、アプリのアイコンと名前。2行目にはその行の「いつから」を出す
    struct AppLabel: View {
        let name: String
        let bundlePath: String?
        let detail: String?

        var body: some View {
            HStack(spacing: Spacing.tight) {
                AppIcon(bundlePath: bundlePath)

                VStack(alignment: .leading, spacing: Spacing.hairline) {
                    Text(verbatim: name)

                    if let detail {
                        Text(detail)
                            .font(.Base.regular)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    /// アプリのアイコン。アプリに入っていないプロセスは歯車の記号にする
    struct AppIcon: View {
        let bundlePath: String?

        var body: some View {
            Group {
                if let bundlePath {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: bundlePath))
                        .resizable()
                } else {
                    Image(systemName: "gearshape")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: Layout.appIconSize, height: Layout.appIconSize)
            .accessibilityHidden(true)
        }
    }

    /**
     直近24時間の CPU。全体を面で描き、原因のアプリがあれば、走り始めた時刻に縦線を引いてそこから先だけを線で重ねる。
     原因の無い区間まで線を描くと横軸に重なって軸に見えるので描かない。縦軸はデータに合わせ、低い負荷が下に潰れないようにする。
     面と線を同じ縦軸で比べられるよう、どちらも Mac 全体＝100 の割合で描く
     */
    struct LoadChart: View {
        let load: SystemLoad
        let culprit: String?
        let sinceDate: Date?

        @State private var hoverDate: Date?

        var body: some View {
            let history = load.history
            if
                let lastDate = history.last?.date,
                history.count > 1
            {
                let total = String(localized: "Whole Mac", comment: "Chart legend: CPU of the whole Mac")
                let hovered = hoverDate.flatMap { history.nearest(to: $0, by: \.date) }
                Chart {
                    ForEach(history, id: \.date) { sample in
                        AreaMark(
                            x: .value("Date", sample.date),
                            y: .value("CPU", load.macPercent(of: sample.cpuPercent)),
                            series: .value("Series", total)
                        )
                        .foregroundStyle(by: .value("Series", total))
                        .accessibilityValue(SystemLoad.percentText(load.macPercent(of: sample.cpuPercent)))
                    }

                    if
                        let culprit,
                        let sinceDate
                    {
                        // 時刻は原因のアプリの行に「… から」と出ているので、線には文字を添えない
                        RuleMark(x: .value("Date", sinceDate))
                            .foregroundStyle(Color.LoadChart.highlight)
                            .lineStyle(StrokeStyle(lineWidth: Layout.timelineHairlineWidth))

                        ForEach(history.filter { $0.date >= sinceDate }, id: \.date) { sample in
                            LineMark(
                                x: .value("Date", sample.date),
                                y: .value("CPU", load.macPercent(of: sample.cpuPercent(of: culprit))),
                                series: .value("Series", culprit)
                            )
                            .foregroundStyle(by: .value("Series", culprit))
                            .lineStyle(StrokeStyle(lineWidth: Layout.chartLineWidth))
                            .accessibilityValue(SystemLoad.percentText(load.macPercent(of: sample.cpuPercent(of: culprit))))
                        }
                    }

                    if let hovered {
                        RuleMark(x: .value("Date", hovered.date))
                            .foregroundStyle(Color.secondary)
                            .lineStyle(StrokeStyle(lineWidth: Layout.timelineHairlineWidth))
                            .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                                ChartTooltip(title: MonitoredItem.formatRunDate(hovered.date, now: lastDate), rows: tooltipRows(of: hovered, total: total))
                            }
                    }
                }
                .chartForegroundStyleScale(
                    domain: [total] + [culprit].compactMap { $0 },
                    range: [Color.LoadChart.total, Color.LoadChart.highlight]
                )
                .chartXScale(domain: lastDate.addingTimeInterval(-LoadHistory.retention)...lastDate)
                .chartXAxis {
                    AxisMarks { _ in
                        AxisValueLabel()
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine()

                        AxisValueLabel {
                            if let percent = value.as(Double.self) {
                                Text(SystemLoad.percentText(percent))
                            }
                        }
                    }
                }
                .chartHoverDate($hoverDate)
                .frame(height: Layout.speedChartHeight)
                .padding(.vertical, Spacing.micro)
            } else {
                Text("CPU history appears here as checks accumulate.")
                    .foregroundStyle(.secondary)
            }
        }

        /// 原因のアプリは、線を描いている区間（走り始めてから）だけ添える
        private func tooltipRows(of sample: LoadSample, total: String) -> [ChartTooltip.Row] {
            var rows = [
                ChartTooltip.Row(
                    title: total,
                    value: SystemLoad.percentText(load.macPercent(of: sample.cpuPercent)),
                    color: Color.LoadChart.total
                ),
            ]
            if
                let culprit,
                let sinceDate,
                sample.date >= sinceDate
            {
                rows.append(
                    ChartTooltip.Row(
                        title: culprit,
                        value: SystemLoad.percentText(load.macPercent(of: sample.cpuPercent(of: culprit))),
                        color: Color.LoadChart.highlight
                    )
                )
            }
            return rows
        }
    }
}

extension SystemLoad {
    /// 詳細に並べるアプリの数。原因を指すのに足り、プロセス一覧にはならない数
    static let listedConsumerCount = 5

    var topConsumers: [Consumer] {
        Array(consumers.prefix(Self.listedConsumerCount))
    }

    /// 名前を打たせると綴り違いに気づけないので、詳細の行から選ばせる
    func muteAction(for consumer: Consumer) -> ItemAction {
        if mutedCPUConsumers.contains(consumer.name) {
            ItemAction(
                title: String(localized: "Unmute CPU Alerts", comment: "Context menu action that reports an app again when it keeps using the CPU"),
                systemImage: "bell",
                operation: .setCPUAlertsMuted(false, name: consumer.name)
            )
        } else {
            ItemAction(
                title: String(localized: "Mute CPU Alerts", comment: "Context menu action that stops reporting an app that keeps using the CPU"),
                systemImage: "bell.slash",
                operation: .setCPUAlertsMuted(true, name: consumer.name)
            )
        }
    }

    var topMemoryConsumers: [MemoryConsumer] {
        Array(memoryConsumers.prefix(Self.listedConsumerCount))
    }

    /// 熱で絞られておらず（fair までは絞らない）、メモリにも余裕がある（スワップが溜まっておらず、最近終了されたプロセスも無い）
    var isThermalAndMemoryNormal: Bool {
        [.nominal, .fair].contains(thermalState)
            && memoryPressure == .normal
            && !LoadCheck.isSwapFilling(memory)
            && !LoadCheck.hasRecentJetsam(memory, now: checkDate)
    }
}
