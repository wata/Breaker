import Foundation

/**
 CPU を使い続けていても知らせないアプリの名前。負荷の詳細の右クリックで足し、設定で一覧して外す。
 判定のたびに UserDefaults から読み直すので、保存するだけで次の判定から効く
 */
enum MutedCPUConsumers {
    /// アプリの名前の配列を UserDefaults に入れておくキー
    static let key = "mutedCPUConsumers"

    static func names(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    static func setMuted(_ isMuted: Bool, name: String, in defaults: UserDefaults) {
        var names = names(in: defaults)
        if isMuted {
            names.insert(name)
        } else {
            names.remove(name)
        }
        defaults.set(names.sorted(), forKey: key)
    }
}
