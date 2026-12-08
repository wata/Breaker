import Foundation

/// 負荷の値の書式。詳細とサイドバーで同じ書き方にそろえるため、どれも `String` を返す
extension SystemLoad {
    /// `42%`・`170%`。渡した値の基準（1コア＝100 か Mac 全体＝100 か）のまま書く
    static func percentText(_ percent: Double, locale: Locale = .current) -> String {
        (percent / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    /**
     メモリの量（`16 GB`）。ストレージと同じ 1000 単位では 16 GiB の Mac が「17.18 GB」になり、
     買ったときの容量と違って見えるので、macOS のメモリの表記と同じ 1024 単位で書く
     */
    static func memoryText(_ bytes: Int64, locale: Locale = .current) -> String {
        bytes.formatted(.byteCount(style: .memory).locale(locale))
    }

    /// サイドバーの行の2行目（`CPU 42% · Xcode`）。いちばん使っているアプリを添えて、何が重いかを行だけで読めるようにする
    func summary(locale: Locale = .current) -> String {
        let cpu = String(
            localized: LocalizedStringResource("CPU \(Self.percentText(macPercent(of: cpuPercent), locale: locale))", comment: "Sidebar: CPU usage as a share of the whole Mac (all cores), e.g. CPU 42%"),
            language: locale
        )
        if let top = consumers.first {
            return "\(cpu) · \(top.name)"
        } else {
            return cpu
        }
    }
}

extension SystemLoad.ThermalState {
    var title: String {
        switch self {
        case .nominal, .fair:
            String(localized: "Normal", comment: "Thermal state of the Mac: not throttled")

        case .serious:
            String(localized: "Hot, CPU slowed down", comment: "Thermal state of the Mac: macOS throttles the CPU")

        case .critical:
            String(localized: "Very hot, CPU slowed down", comment: "Thermal state of the Mac: macOS throttles the CPU heavily")
        }
    }
}

extension SystemLoad.MemoryPressure {
    var title: String {
        switch self {
        case .normal:
            String(localized: "Normal", comment: "Memory pressure of the Mac: enough memory")

        case .warning:
            String(localized: "High", comment: "Memory pressure of the Mac: memory is getting tight")

        case .critical:
            String(localized: "Critical", comment: "Memory pressure of the Mac: memory is running out")
        }
    }
}
