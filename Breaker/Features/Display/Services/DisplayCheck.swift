import Foundation

/**
 外部モニターの判定。4K を DisplayPort から HDMI への変換でつなぐと、モニターは 60 Hz を出せるのに 30 Hz に落ち、
 カーソルやスクロールがカクつくのに気づきにくかった（2026-12-08）。わざと低くしている人もいるので、要確認でも通知しない（利用者の判断）
 */
enum DisplayCheck {
    /// これ未満は、目で見てカクつく低さ。50 Hz の地域の設定を誤検知しないよう 50 にする
    static let lowRefreshRateThreshold = 50.0
    /// 選べるモードにこれ以上のものがあれば、この接続でも滑らかに出せる。59.94 Hz のモードを数えるため 60 より少し下にする
    static let smoothRefreshRateThreshold = 59.0

    static func isRefreshRateLow(_ monitor: DisplaySetup.Monitor) -> Bool {
        monitor.refreshRate > 0
            && monitor.refreshRate < lowRefreshRateThreshold
            && monitor.maximumRefreshRate >= smoothRefreshRateThreshold
    }

    /// 理由に数値を入れない（通知はしないが、状態の変化として扱われるので値の揺れで変わらないようにする）。どのモニターかを補足に出す
    static func status(of setup: DisplaySetup) -> ItemStatus {
        let lowMonitors = setup.monitors.filter(isRefreshRateLow).map(\.name).uniqued()
        if lowMonitors.isEmpty {
            return .ok
        } else {
            return .warning(
                reason: String(localized: "Display runs at a low refresh rate", comment: "Reason of the display item when an external display runs below 50 Hz although a 60 Hz mode is available. The monitor names are shown separately"),
                note: lowMonitors.joined(separator: ", ")
            )
        }
    }
}
