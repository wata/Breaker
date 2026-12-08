import Foundation

/// つないでいる外部モニター。チェックごとに作り直し、項目の詳細として持つ。内蔵のディスプレイは入れない
struct DisplaySetup: Hashable, Sendable {
    struct Monitor: Identifiable, Hashable, Sendable {
        /// `CGDirectDisplayID`。同じ機種を2台つなぐと名前もモードも同じになるので、見分けに使う
        let id: UInt32
        let name: String
        /// 今のモードのリフレッシュレート（Hz）。macOS が値を持たないモードでは 0
        let refreshRate: Double
        /// 今の接続で選べるモードの中で一番高いリフレッシュレート（Hz）。解像度を下げれば出せるものも含む
        let maximumRefreshRate: Double
        /// 見た目の大きさ（ポイント）。設定の「解像度」に出る値
        let width: Int
        let height: Int
    }

    /// 並びは macOS が返す順（メインのモニターが先）
    let monitors: [Monitor]
}
