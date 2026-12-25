import Foundation

/**
 負荷の判定。一時的な負荷（数分のビルドなど）では鳴らさず、放っておくと続く負荷（止まらないプロセス・熱・メモリ不足）だけを要確認にする。
 理由の文言には数値を入れない。通知は状態が変わったときに出すので、数値が変わるたびに通知が出てしまう
 */
enum LoadCheck {
    enum Finding: Hashable, Sendable {
        /// 熱で macOS が CPU を絞っている
        case thermalThrottling
        /// 同じアプリ（プロセス）が CPU を使い続けている
        case sustainedConsumer(name: String)
        case memoryShortage
        /// スワップが物理メモリの半分を超えて溜まっている。メモリプレッシャーが危険にならないまま Mac 全体が重くなる
        case swapFilling
        /// macOS がメモリ不足でプロセスを終了させた（JetsamEvent）
        case processesTerminated

        /// メモリが足りないことによる要確認。メモリを使っているアプリを読んで見せる
        var isMemoryProblem: Bool {
            switch self {
            case .memoryShortage, .swapFilling, .processesTerminated:
                true

            case .thermalThrottling, .sustainedConsumer:
                false
            }
        }

        var status: ItemStatus {
            switch self {
            case .thermalThrottling:
                .warning(reason: String(localized: "Mac is hot and slowed down", comment: "Reason of the system load item when macOS throttles the CPU because of heat"))

            case .sustainedConsumer(let name):
                .warning(reason: String(localized: "\(name) keeps using the CPU", comment: "Reason of the system load item when one app or process has used a lot of CPU for a while, e.g. Xcode keeps using the CPU"))

            case .memoryShortage:
                .warning(reason: String(localized: "Memory is running low", comment: "Reason of the system load item when the memory pressure is critical"))

            case .swapFilling:
                .warning(reason: String(localized: "Swap is filling up", comment: "Reason of the system load item when the swap used on disk has grown to half of the physical memory or more"))

            case .processesTerminated:
                .warning(reason: String(localized: "Apps were closed to free memory", comment: "Reason of the system load item when macOS recently terminated processes because memory ran out (a Jetsam event)"))
            }
        }
    }

    static let mutedCPUConsumersKey = "mutedCPUConsumers"

    static func mutedCPUConsumers(from text: String) -> Set<String> {
        Set(text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })
    }

    /// 続いているとみなす長さ。ふつうのビルドやアップデートの展開はこれより短く終わる
    static let sustainedWindow: TimeInterval = 10 * 60
    /// 使い続けているとみなす量（1コア＝100 の %）。1コアの半分を平均で使い続けるのは、待機中のアプリではまず無い
    static let sustainedPercent = 50.0
    /**
     判定に要る記録の件数。スリープ明けやアプリの起動直後で記録が少ないうちは、たまたま高い1〜2回で決めない。
     1分ごとに記録するので、10分の窓に8件あれば途切れていないとみなす
     */
    static let minimumSampleCount = 8
    /**
     窓の中で使っていた記録の割合。平均だけだと、数分だけ全力で走ったビルドも平均を押し上げて鳴ってしまうので、
     ほとんどの時間に使っていたことも求める
     */
    static let presenceRatio = 0.8
    /**
     スワップの使用量が物理メモリに対してこれ以上なら溜まっているとみなす。32 GB の Mac で 27 GB のスワップを使い、
     メモリプレッシャーは正常のまま全体が重くなっていた（2026-12-08）
     */
    static let swapShareThreshold = 0.5
    /// メモリ不足でプロセスが終了された報告を、どれだけの間「最近」とみなすか。1日1回の再起動のような間隔で起きていれば見える長さ
    static let jetsamWindow: TimeInterval = 24 * 60 * 60

    /**
     CPU の側とメモリの側から、それぞれ一番重い問題を1つずつ、メモリ → CPU の順に返す。両方起きていると、片方だけ見せても
     もう片方が「正常」の行に隠れてしまう（利用者の判断で両方出す）。
     メモリを先にするのは、スワップが溜まると Mac 全体が重くなり、1つのアプリの CPU より影響が大きいから。スワップが満杯の Mac で
     見出しが「Alpaca が CPU を使い続けています」になり、メモリが補足に隠れていた（2026-12-09、利用者の判断でメモリを先にした）。
     CPU の側は熱 → 使い続けているアプリの順。熱で絞られていると CPU の値も熱のせいで悪く見えるので、そのときはアプリを見ない。
     メモリの側は今足りないこと → スワップ → 終了された記録の順にし、今起きていることを先に出す。メモリは熱で悪く見えないので、熱でも見る
     */
    static func findings(in load: SystemLoad, now: Date) -> [Finding] {
        let cpu = [.serious, .critical].contains(load.thermalState)
            ? Finding.thermalThrottling
            : sustainedConsumer(in: load.history, now: now, excluding: load.mutedCPUConsumers).map { Finding.sustainedConsumer(name: $0) }
        let memory = (load.memoryPressure == .critical ? Finding.memoryShortage : nil)
            ?? (isSwapFilling(load.memory) ? Finding.swapFilling : nil)
            ?? (hasRecentJetsam(load.memory, now: now) ? Finding.processesTerminated : nil)
        return [memory, cpu].compactMap { $0 }
    }

    /**
     項目の状態。理由は先頭の問題にし、もう1つあれば補足に並べる。どちらも数値を入れない理由なので、値の揺れで通知し直さない。
     新しく2つ目の問題が出たときは状態が変わるので、もう一度知らせる
     */
    static func status(of findings: [Finding]) -> ItemStatus {
        let others = findings.dropFirst().compactMap(\.status.reason)
        if let headline = findings.first?.status.reason {
            return .warning(reason: headline, note: others.isEmpty ? nil : others.formatted(.list(type: .and)))
        } else {
            return .ok
        }
    }

    static func isSwapFilling(_ memory: SystemLoad.Memory) -> Bool {
        memory.physicalBytes > 0 && Double(memory.swapUsedBytes) >= Double(memory.physicalBytes) * swapShareThreshold
    }

    static func hasRecentJetsam(_ memory: SystemLoad.Memory, now: Date) -> Bool {
        memory.lastJetsamDate.map { $0 > now.addingTimeInterval(-jetsamWindow) } ?? false
    }

    /**
     窓の中の平均が基準を超え、かつ窓のほとんどの記録で基準の半分以上を使っていたアプリ。
     上下するアプリ（統計を取る常駐アプリなど）は半分の基準で途切れずに数え、短い山のビルドは使っていた記録が少ないので外れる
     */
    static func sustainedConsumer(in history: [LoadSample], now: Date, excluding mutedNames: Set<String>) -> String? {
        let samples = history.filter { $0.date > now.addingTimeInterval(-sustainedWindow) && $0.date <= now }
        guard
            samples.count >= minimumSampleCount,
            let latest = samples.last
        else {
            return nil
        }
        let threshold = sustainedPercent
        return latest.consumers
            .filter { consumer in
                guard !mutedNames.contains(consumer.name) else { return false }
                let presentCount = samples.count { $0.cpuPercent(of: consumer.name) >= threshold / 2 }
                return Double(presentCount) >= Double(samples.count) * presenceRatio
            }
            .map { consumer in (name: consumer.name, average: samples.reduce(0) { $0 + $1.cpuPercent(of: consumer.name) } / Double(samples.count)) }
            .filter { $0.average >= threshold }
            .max { $0.average < $1.average }?
            .name
    }

    /**
     使い続けているアプリが、いつから続けて使っているか。今から記録をさかのぼり、基準を下回った記録の次の時刻を返す。
     記録の残っている一番古いところまで続いていれば、その時刻を返す（「24時間以上前から」と読める）。
     判定は平均で決めるので、上下するアプリが1回だけ基準を下回っても途切れないよう、さかのぼる基準は半分にする
     */
    static func sinceDate(of name: String, in history: [LoadSample]) -> Date? {
        let threshold = sustainedPercent / 2
        return history.reversed()
            .prefix { $0.cpuPercent(of: name) >= threshold }
            .last?
            .date
    }
}

extension SystemLoad {
    /// 使い続けていると判定したアプリ。詳細とプロンプトで原因として指す
    var culprit: String? {
        LoadCheck.findings(in: self, now: checkDate).lazy.compactMap { finding in
            if case .sustainedConsumer(let name) = finding {
                name
            } else {
                nil
            }
        }
        .first
    }
}
