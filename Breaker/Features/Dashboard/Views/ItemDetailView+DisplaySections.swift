import SwiftUI

extension ItemDetailView {
    /**
     外部モニターの詳細。モニターごとに今のリフレッシュレートを出し、低いモニターだけ目立たせて、この接続で選べる最大の値を添える。
     直し方（ケーブル・変換アダプタ）は、低いモニターがあるときだけ節の下に書く
     */
    struct DisplaySections: View {
        let setup: DisplaySetup
        let status: ItemStatus

        var body: some View {
            let highlight = status.isAbnormal ? status : nil
            let hasLowRefreshRate = setup.monitors.contains(where: DisplayCheck.isRefreshRateLow)

            Section {
                ForEach(setup.monitors) { monitor in
                    MonitorRow(monitor: monitor, highlight: DisplayCheck.isRefreshRateLow(monitor) ? highlight : nil)
                }
            } header: {
                Text("Displays")
            } footer: {
                if hasLowRefreshRate {
                    Text("A cable or adapter that can't carry 60 Hz, such as DisplayPort to HDMI, often causes this. Connecting with a DisplayPort or USB-C cable usually brings back 60 Hz.")
                        .font(.Base.regular)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// モニターの名前と見た目の解像度、今のリフレッシュレート。今より高い値を選べるときは最大の値を添える
    struct MonitorRow: View {
        let monitor: DisplaySetup.Monitor
        let highlight: ItemStatus?

        var body: some View {
            LabeledContent {
                VStack(alignment: .trailing, spacing: Spacing.hairline) {
                    HStack(spacing: Spacing.micro) {
                        if let highlight {
                            StatusMark(status: highlight)
                        }

                        Text(monitor.refreshRate > 0 ? DisplaySetup.refreshRateText(monitor.refreshRate) : NetworkHealth.placeholder)
                            .foregroundStyle(highlight?.color ?? .secondary)
                            .monospacedDigit()
                            .textSelection(.enabled)
                    }

                    if monitor.maximumRefreshRate > monitor.refreshRate {
                        Text(
                            "Up to \(DisplaySetup.refreshRateText(monitor.maximumRefreshRate))",
                            comment: "The highest refresh rate available with the current connection, under the current one, e.g. Up to 60 Hz"
                        )
                        .font(.Base.regular)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: Spacing.hairline) {
                    Text(verbatim: monitor.name)

                    Text(verbatim: monitor.sizeText())
                        .font(.Base.regular)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }
}
