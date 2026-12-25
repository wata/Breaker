import Foundation
import Testing
@testable import Breaker

struct RunHistoryTests {
    typealias Record = RunHistory.Record

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func firstObservationStartsWatchingWithoutRun() {
        #expect(RunHistory.updated(nil, saved: nil, runs: 44, now: start) == record(runs: 44, observedAt: start))
    }

    @Test func unchangedRunsKeepLastObservedRun() {
        let now = start.addingTimeInterval(60)
        #expect(RunHistory.updated(record(runs: 44, observedAt: start), saved: nil, runs: 44, now: now) == record(runs: 44, observedAt: now))
    }

    /// 実行は、それを見た1つ前に取り直した時刻より後に始まっている
    @Test func increasedRunsAreRun() {
        let previous = start.addingTimeInterval(1740)
        let now = start.addingTimeInterval(1800)
        #expect(
            RunHistory.updated(record(runs: 44, observedAt: previous), saved: nil, runs: 45, now: now)
                == record(runs: 45, observedAt: now, lastObservedRun: now, lastRunNotBefore: previous, lastRunLogOffsets: [:])
        )
    }

    /// reload で runs が数え直されて減ったときも、実行とみなす
    @Test func decreasedRunsAfterReloadAreRun() {
        let now = start.addingTimeInterval(120)
        #expect(
            RunHistory.updated(record(runs: 44, observedAt: start), saved: nil, runs: 1, now: now)
                == record(runs: 1, observedAt: now, lastObservedRun: now, lastRunNotBefore: start, lastRunLogOffsets: [:])
        )
    }

    /// 未ロードになったら見張りは忘れ、読み込み直したらそこから見張り直す。読み込み直した後の実行は、未ロードになる前に最後に見た時刻より後に始まっている
    @Test func unloadedJobIsWatchedAgainAfterReload() async {
        let history = RunHistory()
        _ = await history.observe(key: "a", runs: 3, now: start)
        #expect(await history.observe(key: "a", runs: nil, now: start.addingTimeInterval(60)) == nil)
        let reloaded = start.addingTimeInterval(120)
        let record = await history.observe(key: "a", runs: 0, now: reloaded)
        #expect(record?.watchStart == reloaded)
        #expect(record?.lastObservedRun == nil)
        #expect(record?.lastRunNotBefore == start)
    }

    /// launchctl が1回だけ見つからないと返しても、最後の実行の下限とログの書き始めの位置は失わない
    @Test func briefNotFoundKeepsLastRunBound() async {
        let history = RunHistory()
        _ = await history.observe(key: "a", runs: 3, logSizes: ["/a.log": 100], now: start)
        let ran = start.addingTimeInterval(60)
        _ = await history.observe(key: "a", runs: 4, logSizes: ["/a.log": 100], now: ran)
        _ = await history.observe(key: "a", runs: nil, now: ran.addingTimeInterval(60))
        let record = await history.observe(key: "a", runs: 4, logSizes: ["/a.log": 100], now: ran.addingTimeInterval(120))
        #expect(record?.lastRunNotBefore == start)
        #expect(record?.lastRunLogOffsets == ["/a.log": 100])
    }

    /// 前回の終了までに見た runs から変わっていれば、その実行は前回最後に見た時刻より後に始まっている
    @Test func changedRunsSinceLastLaunchStartAfterSavedObservation() {
        let saved = RunHistory.Saved(runs: 44, lastObservation: start, lastRunNotBefore: nil)
        let now = start.addingTimeInterval(3600)
        #expect(
            RunHistory.updated(nil, saved: saved, runs: 46, now: now)
                == Record(watchStart: now, runs: 46, lastObservedRun: nil, lastObservation: now, lastRunNotBefore: start)
        )
    }

    /// 前回の終了から走っていなければ、前回の下限をそのまま引き継ぐ
    @Test func unchangedRunsSinceLastLaunchKeepSavedBound() {
        let bound = start.addingTimeInterval(-60)
        let saved = RunHistory.Saved(runs: 44, lastObservation: start, lastRunNotBefore: bound)
        let now = start.addingTimeInterval(3600)
        #expect(
            RunHistory.updated(nil, saved: saved, runs: 44, now: now)
                == Record(watchStart: now, runs: 44, lastObservedRun: nil, lastObservation: now, lastRunNotBefore: bound)
        )
    }

    /// 保存した runs と時刻は、同じ suite で作り直した RunHistory に引き継がれる
    @Test func savedRunsCarryOverToNextLaunch() async throws {
        let defaults = try IsolatedDefaults()
        let previous = RunHistory(defaults: defaults.userDefaults)
        _ = await previous.observe(key: "a", runs: 3, now: start)
        let next = RunHistory(defaults: try #require(UserDefaults(suiteName: defaults.suiteName)))
        let now = start.addingTimeInterval(600)
        #expect(await next.observe(key: "a", runs: 4, now: now)?.lastRunNotBefore == start)
    }

    /// 実行を見たら、1つ前に測ったログの大きさがその実行の書き始めの位置になる
    @Test func runStartsLogAtPreviousSize() {
        let previous = Record(watchStart: start, runs: 44, lastObservedRun: nil, lastObservation: start, lastRunNotBefore: nil, logSizes: ["/a.log": 100])
        let now = start.addingTimeInterval(300)
        let ran = RunHistory.updated(previous, saved: nil, runs: 45, logSizes: ["/a.log": 130], now: now)
        #expect(ran?.lastRunLogOffsets == ["/a.log": 100])
        #expect(ran?.logSizes == ["/a.log": 130])
        // 次の実行までは同じ位置から読み、前の実行の失敗が残っていても最新の実行の分だけを見る
        let idle = RunHistory.updated(ran, saved: nil, runs: 45, logSizes: ["/a.log": 130], now: now.addingTimeInterval(60))
        #expect(idle?.lastRunLogOffsets == ["/a.log": 100])
    }

    /// 起動して初めて見たときは、前回の終了までに見た大きさから、まだ実行を見ていなければ位置は分からない
    @Test func logOffsetsCarryOverFromSaved() {
        let saved = RunHistory.Saved(runs: 44, lastObservation: start, lastRunNotBefore: nil, logSizes: ["/a.log": 100], lastRunLogOffsets: ["/a.log": 40])
        let now = start.addingTimeInterval(3600)
        #expect(RunHistory.updated(nil, saved: saved, runs: 46, now: now)?.lastRunLogOffsets == ["/a.log": 100])
        #expect(RunHistory.updated(nil, saved: saved, runs: 44, now: now)?.lastRunLogOffsets == ["/a.log": 40])
        #expect(RunHistory.updated(nil, saved: nil, runs: 44, now: now)?.lastRunLogOffsets == nil)
    }

    /// 見たことにすると、最後に取り直したときの大きさから読む。次の起動にも引き継ぎ、次の実行を見たらその実行の書き始めに戻る
    @Test func markedLogStartsAtLastObservedSizeUntilNextRun() async throws {
        let defaults = try IsolatedDefaults()
        let history = RunHistory(defaults: defaults.userDefaults)
        _ = await history.observe(key: "a", runs: 3, logSizes: ["/a.log": 100], now: start)
        await history.markLogSeen(key: "a")
        let idle = await history.observe(key: "a", runs: 3, logSizes: ["/a.log": 130], now: start.addingTimeInterval(60))
        #expect(idle?.lastRunLogOffsets == ["/a.log": 100])

        let next = RunHistory(defaults: try #require(UserDefaults(suiteName: defaults.suiteName)))
        let relaunched = await next.observe(key: "a", runs: 3, logSizes: ["/a.log": 130], now: start.addingTimeInterval(120))
        #expect(relaunched?.lastRunLogOffsets == ["/a.log": 100])
        let ran = await next.observe(key: "a", runs: 4, logSizes: ["/a.log": 160], now: start.addingTimeInterval(180))
        #expect(ran?.lastRunLogOffsets == ["/a.log": 130])
    }

    @Test func markingUnknownJobDoesNothing() async {
        let history = RunHistory()
        await history.markLogSeen(key: "a")
        #expect(await history.observe(key: "a", runs: 1, now: start)?.lastRunLogOffsets == nil)
    }

    /// 前の版で保存した、大きさを持たない記録も読める
    @Test func decodesSavedWithoutLogSizes() throws {
        let json = #"{"runs":3,"lastObservation":0}"#
        let saved = try JSONDecoder().decode(RunHistory.Saved.self, from: Data(json.utf8))
        #expect(saved.logSizes == nil)
        #expect(saved.lastRunLogOffsets == nil)
    }

    private func record(runs: Int, observedAt: Date, lastObservedRun: Date? = nil, lastRunNotBefore: Date? = nil, lastRunLogOffsets: [String: Int]? = nil) -> Record {
        Record(watchStart: start, runs: runs, lastObservedRun: lastObservedRun, lastObservation: observedAt, lastRunNotBefore: lastRunNotBefore, lastRunLogOffsets: lastRunLogOffsets)
    }
}
