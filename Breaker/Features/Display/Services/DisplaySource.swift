import AppKit
import CoreGraphics

protocol DisplayReading: Sendable {
    func read() async -> [DisplaySetup.Monitor]
}

/**
 つないでいる外部モニターのモードを CoreGraphics で読む。名前は NSScreen にしか無いのでメインアクターで引く。
 選べるモードの最大のリフレッシュレートは、今の接続（ケーブル・変換アダプタ）で通るものだけが並ぶ
 */
struct DisplayReader: DisplayReading {
    /// 一覧の取り直しを待たせないよう、モードの読み取りはメインアクターの外で行う
    @concurrent
    func read() async -> [DisplaySetup.Monitor] {
        let names = await Self.screenNames()
        return Self.onlineDisplays()
            .filter { CGDisplayIsBuiltin($0) == 0 }
            .compactMap { display in
                CGDisplayCopyDisplayMode(display).map { mode in
                    DisplaySetup.Monitor(
                        id: display,
                        name: names[display] ?? String(localized: "External Display", comment: "Name of a monitor whose name macOS doesn't provide"),
                        refreshRate: mode.refreshRate,
                        maximumRefreshRate: Self.maximumRefreshRate(of: display),
                        width: mode.width,
                        height: mode.height
                    )
                }
            }
    }

    private static func onlineDisplays() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else {
            return []
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else {
            return []
        }
        return Array(displays.prefix(Int(count)))
    }

    /// 解像度が同じで倍率だけ違うモードも並べる。HiDPI のモードにだけ高いリフレッシュレートがあるモニターがある
    private static func maximumRefreshRate(of display: CGDirectDisplayID) -> Double {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
        return modes.map(\.refreshRate).max() ?? 0
    }

    @MainActor
    private static func screenNames() -> [CGDirectDisplayID: String] {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return Dictionary(
            NSScreen.screens.compactMap { screen in
                (screen.deviceDescription[key] as? NSNumber).map { (CGDirectDisplayID($0.uint32Value), screen.localizedName) }
            },
            uniquingKeysWith: { first, _ in first }
        )
    }
}

/// 外部モニターをつないでいるときだけ、項目を1つ返す。内蔵のディスプレイだけなら見るものが無いので出さない
struct DisplaySource: ItemSource {
    let kind = MonitoredItem.Kind.display

    private let reader: any DisplayReading

    init(reader: any DisplayReading = DisplayReader()) {
        self.reader = reader
    }

    func items() async throws -> [MonitoredItem] {
        let monitors = await reader.read()
        guard !monitors.isEmpty else {
            return []
        }
        let setup = DisplaySetup(monitors: monitors)
        return [MonitoredItem(key: "monitors", name: kind.title, status: DisplayCheck.status(of: setup), detail: .display(setup))]
    }
}
