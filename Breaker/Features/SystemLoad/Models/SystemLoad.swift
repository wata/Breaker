import Foundation

/**
 ある時点の Mac の負荷。チェックごとに作り直し、項目の詳細として持つ。
 CPU の値はどれも「1コアを使い切って 100」の % で持つ。アプリごとの値はこのまま見せる（アクティビティモニタの「% CPU」と同じ）。
 Mac 全体に対する割合にすると、1コアを使い切って止まらないアプリが 10 コアの Mac では「10%」になり、暴走しているように読めなかった。
 Mac 全体の値だけは、見せるときに `macPercent(of:)` で全体比に直す（利用者の判断）。アクティビティモニタ下部の「システム」「ユーザ」と
 同じく 100% を超えないようにし、「CPU 210%」のように読めない値を出さない
 */
struct SystemLoad: Hashable, Sendable {
    /// `ProcessInfo.ThermalState` を Sendable な値で持つ。serious 以上で macOS が CPU を絞る
    enum ThermalState: Hashable, Sendable {
        case nominal
        case fair
        case serious
        case critical
    }

    /// `kern.memorystatus_vm_pressure_level`。アクティビティモニタの「メモリプレッシャー」の緑・黄・赤にあたる
    enum MemoryPressure: Hashable, Sendable {
        case normal
        case warning
        case critical
    }

    /**
     スワップと、macOS がメモリ不足でプロセスを終了させた記録。メモリプレッシャーは、スワップに逃がして持ちこたえている間は
     危険にならず、スワップが物理メモリに近いほど溜まって Mac 全体が重くなっていても見えなかった
     */
    struct Memory: Hashable, Sendable {
        let physicalBytes: Int64
        let swapUsedBytes: Int64
        let swapTotalBytes: Int64
        /// 判定の期間の中で、いちばん新しいメモリ不足の JetsamEvent の時刻。無ければ nil（`JetsamReports`）
        let lastJetsamDate: Date?
    }

    /// CPU を使っているアプリ（.app の中の補助プロセスもまとめる）か、アプリに入っていないプロセス
    struct Consumer: Hashable, Sendable {
        let name: String
        /// アプリならその .app のパス。アイコンを出すのに使う
        let bundlePath: String?
        /// 1コアを使い切って 100
        let cpuPercent: Double
    }

    /// メモリを使っているアプリ。`Consumer` と同じまとめ方をする
    struct MemoryConsumer: Hashable, Sendable {
        let name: String
        let bundlePath: String?
        let bytes: Int64
        /// まとめたプロセスのうち一番古い起動時刻。開いたまま忘れているものを見つけられるよう、いつから動いているかを見せる
        let startDate: Date?
    }

    /// 1コアを使い切って 100。見せるときは `macPercent(of:)` で全体比に直す
    let cpuPercent: Double
    let coreCount: Int
    /// 直近1分の平均。コア数より大きいと、CPU を待っている処理がある
    let loadAverage: Double
    let thermalState: ThermalState
    let memoryPressure: MemoryPressure
    let memory: Memory
    /// CPU を使っている順
    let consumers: [Consumer]
    /// メモリを使っている順。毎分 ps を2回走らせないよう、メモリの要確認のときだけ読む。それ以外は空
    let memoryConsumers: [MemoryConsumer]
    /// 古い順。今の値（`cpuPercent`・`consumers`）も最後の1件として入っている
    let history: [LoadSample]
    /// 使い続けていても知らせないアプリの名前（`MutedCPUConsumers`）
    var mutedCPUConsumers: Set<String> = []

    /// 測った時刻。記録の最後の1件が今の値
    var checkDate: Date {
        history.last?.date ?? .now
    }

    /// 1コア＝100 の値を、Mac 全体を 100 とした割合に直す
    func macPercent(of corePercent: Double) -> Double {
        corePercent / Double(max(coreCount, 1))
    }
}

/// 1分ごとの記録。24時間分を残してグラフに描き、続いている負荷の判定に使う
struct LoadSample: Codable, Hashable, Sendable {
    struct Consumer: Codable, Hashable, Sendable {
        let name: String
        let cpuPercent: Double
    }

    let date: Date
    let cpuPercent: Double
    /// 使っている順に `LoadHistory.consumerLimit` 件まで
    let consumers: [Consumer]

    func cpuPercent(of name: String) -> Double {
        consumers.first { $0.name == name }?.cpuPercent ?? 0
    }
}
