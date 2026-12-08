import Foundation
import Testing
@testable import Breaker

struct DisplayTests {
    private static func monitor(
        id: UInt32 = 1,
        name: String = "DELL P2715Q",
        refreshRate: Double,
        maximumRefreshRate: Double = 60
    ) -> DisplaySetup.Monitor {
        DisplaySetup.Monitor(id: id, name: name, refreshRate: refreshRate, maximumRefreshRate: maximumRefreshRate, width: 2560, height: 1440)
    }

    /// 60 Hz を選べるのに 50 Hz 未満で動いているモニターだけ要確認にする（DP→HDMI で 4K が 30 Hz に落ちていた実例）
    @Test func lowRefreshRateNeedsAttention() {
        #expect(DisplayCheck.isRefreshRateLow(Self.monitor(refreshRate: 30)))
        #expect(DisplayCheck.isRefreshRateLow(Self.monitor(refreshRate: 30, maximumRefreshRate: 59.94)))
        // 50 Hz の設定、60 Hz を出せないモニター、値を持たないモード（0）は要確認にしない
        #expect(!DisplayCheck.isRefreshRateLow(Self.monitor(refreshRate: 50)))
        #expect(!DisplayCheck.isRefreshRateLow(Self.monitor(refreshRate: 30, maximumRefreshRate: 30)))
        #expect(!DisplayCheck.isRefreshRateLow(Self.monitor(refreshRate: 0)))
    }

    /// 同じ機種が2台とも低ければ、補足の名前は1つにまとめる
    @Test func statusNamesSlowMonitorsOnce() {
        let setup = DisplaySetup(monitors: [
            Self.monitor(id: 1, refreshRate: 30),
            Self.monitor(id: 2, refreshRate: 30),
            Self.monitor(id: 3, name: "LG UltraFine", refreshRate: 60),
        ])
        #expect(DisplayCheck.status(of: setup) == .warning(reason: "Display runs at a low refresh rate", note: "DELL P2715Q"))
        #expect(DisplayCheck.status(of: DisplaySetup(monitors: [Self.monitor(refreshRate: 60)])) == .ok)
    }

    /// 外部モニターが無ければ項目を出さない。あれば1件で、要確認でも通知・バッジには数えない（利用者の判断）
    @Test func sourceShowsItemOnlyWithExternalMonitors() async throws {
        #expect(try await DisplaySource(reader: StubDisplayReader(monitors: [])).items().isEmpty)
        let items = try await DisplaySource(reader: StubDisplayReader(monitors: [Self.monitor(refreshRate: 30)])).items()
        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(item.kind == .display)
        #expect(item.status.isAbnormal)
        #expect(!item.isReportedAbnormal)
    }

    /// サイドバーの2行目は、同じ名前を「×2」にまとめる
    @Test func summaryGroupsSameNames() {
        let setup = DisplaySetup(monitors: [
            Self.monitor(id: 1, refreshRate: 60),
            Self.monitor(id: 2, refreshRate: 60),
            Self.monitor(id: 3, name: "LG UltraFine", refreshRate: 60),
        ])
        #expect(setup.summary() == "DELL P2715Q ×2, LG UltraFine")
        #expect(DisplaySetup.refreshRateText(59.94, locale: Locale(identifier: "en_US")) == "59.94 Hz")
        #expect(DisplaySetup.refreshRateText(30, locale: Locale(identifier: "en_US")) == "30 Hz")
    }
}

/// 他のテストの部品と名前がぶつからないよう、このテストの中に入れる
extension DisplayTests {
    struct StubDisplayReader: DisplayReading {
        let monitors: [DisplaySetup.Monitor]

        func read() async -> [DisplaySetup.Monitor] {
            monitors
        }
    }
}
