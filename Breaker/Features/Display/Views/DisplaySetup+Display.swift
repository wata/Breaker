import Foundation

/// 外部モニターの値の書式。詳細・サイドバー・AI 用のプロンプトで同じ書き方にそろえるため、どれも `String` を返す
extension DisplaySetup {
    /// `60 Hz`・`59.94 Hz`
    static func refreshRateText(_ hertz: Double, locale: Locale = .current) -> String {
        "\(hertz.formatted(.number.precision(.fractionLength(0...2)).locale(locale))) Hz"
    }

    /// サイドバーの行の2行目（`DELL P2715Q ×2`・`DELL P2715Q, LG UltraFine`）。何をつないでいるかを行だけで読めるようにする
    func summary() -> String {
        let names = monitors.map(\.name)
        return names.uniqued()
            .map { name in
                let count = names.count { $0 == name }
                return count > 1 ? "\(name) ×\(count)" : name
            }
            .joined(separator: ", ")
    }
}

extension DisplaySetup.Monitor {
    /// `2560 × 1440`
    func sizeText(locale: Locale = .current) -> String {
        "\(width.formatted(.number.grouping(.never).locale(locale))) × \(height.formatted(.number.grouping(.never).locale(locale)))"
    }
}
