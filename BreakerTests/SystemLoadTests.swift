import Foundation
import Synchronization
import Testing
@testable import Breaker

struct SystemLoadTests {
    /// `ps -Ao pcpu=,comm=` の実際の出力の形。パスに空白を含む行と、パスを持たないプロセスがある
    @Test func parsesProcessList() {
        let text = """
         90.4 kernel_task
         61.2 /Applications/Xcode-27.2.0.app/Contents/SharedFrameworks/SwiftBuild.framework/Versions/A/PlugIns/SWBBuildService.bundle/Contents/MacOS/SWBBuildService
          7.9 /Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)
          broken
        """
        let processes = ProcessList.parse(text)
        #expect(processes.count == 3)
        #expect(processes[0] == ProcessUsage(cpuPercent: 90.4, executable: "kernel_task"))
        #expect(processes[2].executable.hasSuffix("Google Chrome Helper (Renderer)"))
    }

    /// アプリの中の補助プロセスは一番外側のアプリにまとめ、% は足し合わせる（1コア＝100%）
    @Test func groupsProcessesByOutermostApp() {
        let processes = [
            ProcessUsage(cpuPercent: 120, executable: "/Applications/Xcode-27.2.0.app/Contents/Developer/usr/bin/swift-frontend"),
            ProcessUsage(cpuPercent: 60, executable: "/Applications/Xcode-27.2.0.app/Contents/SharedFrameworks/X.framework/Helper.app/Contents/MacOS/Helper"),
            ProcessUsage(cpuPercent: 50, executable: "/usr/sbin/coreaudiod"),
            ProcessUsage(cpuPercent: 10, executable: "kernel_task"),
        ]
        let consumers = SystemLoad.Consumer.consumers(from: processes) { $0.contains("Xcode") ? "Xcode" : nil }
        #expect(consumers.map(\.name) == ["Xcode", "coreaudiod", "kernel_task"])
        #expect(consumers[0].bundlePath == "/Applications/Xcode-27.2.0.app")
        #expect(consumers[0].cpuPercent == 180)
    }

    /// 同じ表示名のアプリ（Xcode の2つの版）は1つにまとめる。記録と判定は名前で引くので、分かれると片方が漏れる
    @Test func mergesAppsWithTheSameName() {
        let processes = [
            ProcessUsage(cpuPercent: 30, executable: "/Applications/Xcode-27.2.0.app/Contents/MacOS/Xcode"),
            ProcessUsage(cpuPercent: 20, executable: "/Applications/Xcode-27.1.0.app/Contents/MacOS/Xcode"),
        ]
        let consumers = SystemLoad.Consumer.consumers(from: processes) { _ in "Xcode" }
        #expect(consumers.map(\.name) == ["Xcode"])
        #expect(consumers[0].cpuPercent == 50)
    }

    /// 同じ名前のアプリがまとまったときは、一番重いプロセスの .app のパスを出す。どのコピーが重いのか分かるように
    @Test func usesBundlePathOfHeaviestProcess() {
        let processes = [
            ProcessUsage(cpuPercent: 0, executable: "/private/var/folders/X/d/Wrapper/Golf.app/PlugIns/Widget.appex/Widget"),
            ProcessUsage(cpuPercent: 95, executable: "/Users/me/Library/Developer/Xcode/UserData/Previews/Simulator Devices/A/Golf.app/Golf"),
        ]
        let consumers = SystemLoad.Consumer.consumers(from: processes) { _ in "NiceOn" }
        #expect(consumers.map(\.name) == ["NiceOn"])
        #expect(consumers[0].bundlePath == "/Users/me/Library/Developer/Xcode/UserData/Previews/Simulator Devices/A/Golf.app")
    }

    /// 表示名が読めないアプリは .app を除いたファイル名にする
    @Test func fallsBackToBundleFileName() {
        let processes = [ProcessUsage(cpuPercent: 10, executable: "/Applications/HomeReel.app/Contents/MacOS/HomeReel")]
        let consumers = SystemLoad.Consumer.consumers(from: processes) { _ in nil }
        #expect(consumers.map(\.name) == ["HomeReel"])
    }

    // MARK: - 判定

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// 1分ごとの記録を、今から `minutes` 分さかのぼって作る
    private static func history(minutes: Int, share: (Int) -> Double) -> [LoadSample] {
        (0..<minutes).reversed().map { minutesAgo in
            LoadSample(
                date: now.addingTimeInterval(-Double(minutesAgo) * 60),
                cpuPercent: share(minutesAgo),
                consumers: [LoadSample.Consumer(name: "Reel", cpuPercent: share(minutesAgo))]
            )
        }
    }

    static let normalMemory = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 1 << 30, swapTotalBytes: 2 << 30, lastJetsamDate: nil)

    private static func load(
        history: [LoadSample],
        thermalState: SystemLoad.ThermalState = .nominal,
        memoryPressure: SystemLoad.MemoryPressure = .normal,
        memory: SystemLoad.Memory = normalMemory
    ) -> SystemLoad {
        SystemLoad(
            cpuPercent: history.last?.cpuPercent ?? 0,
            coreCount: 10,
            loadAverage: 1,
            thermalState: thermalState,
            memoryPressure: memoryPressure,
            memory: memory,
            consumers: [],
            memoryConsumers: [],
            history: history
        )
    }

    /// 知らせないアプリを除いても、ほかのアプリ・熱・メモリの要確認は今までどおり出す
    @Test func mutedCPUConsumersLeaveOtherLoadAlertsIntact() {
        let mutedNames: Set = ["WindowServer", "Conductor"]
        let mutedHistory = Self.history(minutes: 10) { _ in 60 }.map { sample in
            LoadSample(date: sample.date, cpuPercent: 240, consumers: [
                .init(name: "WindowServer", cpuPercent: 130),
                .init(name: "Conductor", cpuPercent: 110)
            ])
        }
        var load = Self.load(history: mutedHistory)
        #expect(LoadCheck.findings(in: load, now: Self.now) == [.sustainedConsumer(name: "WindowServer")])

        load.mutedCPUConsumers = mutedNames
        #expect(LoadCheck.findings(in: load, now: Self.now).isEmpty)
        #expect(load.history == mutedHistory)

        let mixedHistory = mutedHistory.map { sample in
            LoadSample(date: sample.date, cpuPercent: 300, consumers: sample.consumers + [
                .init(name: "Reel", cpuPercent: 60)
            ])
        }
        load = Self.load(history: mixedHistory)
        load.mutedCPUConsumers = mutedNames
        #expect(LoadCheck.findings(in: load, now: Self.now) == [.sustainedConsumer(name: "Reel")])

        load = Self.load(history: mutedHistory, thermalState: .serious, memoryPressure: .critical)
        load.mutedCPUConsumers = mutedNames
        #expect(Set(LoadCheck.findings(in: load, now: Self.now)) == [.thermalThrottling, .memoryShortage])
    }

    /// 詳細の右クリックで足した名前を次の判定が読み、もう一度押すと外れる
    @MainActor
    @Test func mutingFromDetailAppliesToNextCheck() async throws {
        let defaults = try IsolatedDefaults()
        let performer = ItemActionPerformer(workspace: StubWorkspace(), pasteboard: StubPasteboard(), defaults: defaults.userDefaults)
        var load = Self.load(history: Self.history(minutes: 30) { _ in 60 })
        let consumer = SystemLoad.Consumer(name: "Reel", bundlePath: nil, cpuPercent: 60)
        #expect(load.culprit == "Reel")

        let mute = load.muteAction(for: consumer)
        #expect(mute.title == "Mute CPU Alerts")
        #expect(mute.operation.changesState)
        try await performer.perform(mute.operation)
        load.mutedCPUConsumers = MutedCPUConsumers.names(in: defaults.userDefaults)
        #expect(load.mutedCPUConsumers == ["Reel"])
        #expect(load.culprit == nil)

        let unmute = load.muteAction(for: consumer)
        #expect(unmute.title == "Unmute CPU Alerts")
        try await performer.perform(unmute.operation)
        #expect(MutedCPUConsumers.names(in: defaults.userDefaults).isEmpty)
    }

    /// 検出は毎回読み直した名前を判定と詳細に渡す
    @Test func sourceReadsMutedConsumersOnEachCheck() async throws {
        let directory = try TemporaryDirectory()
        let muted = Mutex<Set<String>>([])
        let source = SystemLoadSource(
            processList: StubProcessList(),
            memoryList: StubMemoryList(processes: []),
            readings: { SystemReadings(coreCount: 10, loadAverage: 1, thermalState: .nominal, memoryPressure: .normal, memory: Self.normalMemory) },
            history: LoadHistory(fileURL: directory.url.appending(path: "load.json")),
            mutedCPUConsumers: { muted.withLock { $0 } },
            now: { Self.now }
        )
        for names in [Set<String>(), ["Reel"]] {
            muted.withLock { $0 = names }
            guard case .systemLoad(let load) = try await source.items().first?.detail else {
                Issue.record("not a system load item")
                return
            }
            #expect(load.mutedCPUConsumers == names)
        }
    }

    /// 1コアの半分（50%）以上を10分続けて使えば、使い続けているとみなす
    @Test func sustainedConsumer() {
        let history = Self.history(minutes: 30) { _ in 60 }
        #expect(LoadCheck.findings(in: Self.load(history: history), now: Self.now).first == .sustainedConsumer(name: "Reel"))
    }

    /// 数分のビルドのような短い山では鳴らさない
    @Test func shortBurstIsIgnored() {
        let history = Self.history(minutes: 30) { $0 < 3 ? 900 : 10 }
        #expect(LoadCheck.findings(in: Self.load(history: history), now: Self.now).first == nil)
    }

    /// 起動直後で記録が少ないうちは決めない
    @Test func needsEnoughSamples() {
        let history = Self.history(minutes: 5) { _ in 500 }
        #expect(LoadCheck.findings(in: Self.load(history: history), now: Self.now).first == nil)
    }

    /// 上下するアプリも、平均が基準を超えていれば使い続けている
    @Test func fluctuatingConsumerUsesAverage() {
        let history = Self.history(minutes: 10) { $0.isMultiple(of: 2) ? 80 : 30 }
        #expect(LoadCheck.findings(in: Self.load(history: history), now: Self.now).first == .sustainedConsumer(name: "Reel"))
    }

    /// 熱はアプリより先に言う。熱で絞られているとほかの値も悪く見える
    @Test func thermalComesFirst() {
        let history = Self.history(minutes: 30) { _ in 60 }
        #expect(LoadCheck.findings(in: Self.load(history: history, thermalState: .serious), now: Self.now).first == .thermalThrottling)
        #expect(LoadCheck.findings(in: Self.load(history: [], memoryPressure: .critical), now: Self.now).first == .memoryShortage)
    }

    /// スワップが物理メモリの半分以上なら、メモリプレッシャーが正常でも要確認にする（32 GB で 27 GB 使っていた実例）
    @Test func swapFilling() {
        let filling = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 27 << 30, swapTotalBytes: 28 << 30, lastJetsamDate: nil)
        let half = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 16 << 30, swapTotalBytes: 17 << 30, lastJetsamDate: nil)
        let below = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 15 << 30, swapTotalBytes: 16 << 30, lastJetsamDate: nil)
        #expect(LoadCheck.findings(in: Self.load(history: [], memory: filling), now: Self.now).first == .swapFilling)
        #expect(LoadCheck.findings(in: Self.load(history: [], memory: half), now: Self.now).first == .swapFilling)
        #expect(LoadCheck.findings(in: Self.load(history: [], memory: below), now: Self.now).first == nil)
    }

    /// 1つのプロセスが上限を超えただけの報告はメモリ不足に数えない。読めない報告は名前だけで数える
    @Test func jetsamReportsCountOnlyMemoryShortage() {
        #expect(!JetsamReports.isMemoryShortage(report: #"{"processes":[{"reason" : "per-process-limit"}]}"#))
        #expect(JetsamReports.isMemoryShortage(report: #"{"processes":[{"reason" : "per-process-limit"},{"reason" : "vm-pageshortage"}]}"#))
        #expect(JetsamReports.isMemoryShortage(report: nil))
    }

    /// メモリ不足でプロセスが終了された報告は、24時間のうちだけ要確認にする
    @Test func recentJetsam() {
        let recent = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 0, swapTotalBytes: 0, lastJetsamDate: Self.now.addingTimeInterval(-23 * 3600))
        let old = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 0, swapTotalBytes: 0, lastJetsamDate: Self.now.addingTimeInterval(-25 * 3600))
        #expect(LoadCheck.findings(in: Self.load(history: [], memory: recent), now: Self.now).first == .processesTerminated)
        #expect(LoadCheck.findings(in: Self.load(history: [], memory: old), now: Self.now).first == nil)
    }

    /// CPU とメモリの両方に問題があれば両方を返し、理由はメモリ、補足に CPU を並べる。熱でもメモリは見る
    @Test func cpuAndMemoryFindingsTogether() {
        let filling = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 20 << 30, swapTotalBytes: 21 << 30, lastJetsamDate: nil)
        let history = Self.history(minutes: 30) { _ in 60 }
        let findings = LoadCheck.findings(in: Self.load(history: history, memory: filling), now: Self.now)
        #expect(findings == [.swapFilling, .sustainedConsumer(name: "Reel")])
        #expect(LoadCheck.status(of: findings).reason == LoadCheck.Finding.swapFilling.status.reason)
        #expect(LoadCheck.status(of: findings).note == LoadCheck.Finding.sustainedConsumer(name: "Reel").status.reason)
        #expect(LoadCheck.findings(in: Self.load(history: history, thermalState: .serious, memory: filling), now: Self.now) == [.swapFilling, .thermalThrottling])
        #expect(LoadCheck.status(of: []) == .ok)
        #expect(Self.load(history: history, memory: filling).culprit == "Reel")
    }

    /// メモリの中では、今足りないこと → スワップ → 終了された記録の順に1つだけ出す
    @Test func memoryFindingOrder() {
        let both = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 20 << 30, swapTotalBytes: 21 << 30, lastJetsamDate: Self.now)
        #expect(LoadCheck.findings(in: Self.load(history: [], memoryPressure: .critical, memory: both), now: Self.now).first == .memoryShortage)
        #expect(LoadCheck.findings(in: Self.load(history: [], memory: both), now: Self.now).first == .swapFilling)
        #expect(LoadCheck.Finding.swapFilling.isMemoryProblem)
        #expect(!LoadCheck.Finding.thermalThrottling.isMemoryProblem)
    }

    /// `ps -Ao pid=,rss=,etime=,comm=` の出力。rss は KiB、etime は `[[dd-]hh:]mm:ss`。
    /// 量は footprint を読めたらそれ、読めない（root の）プロセスは rss
    @Test func parsesMemoryList() {
        let text = """
            1  21392 5-02:51:30 /sbin/launchd
          512 439000    12:05 /Applications/Slack.app/Contents/Frameworks/Slack Helper (Renderer).app/Contents/MacOS/Slack Helper (Renderer)
          broken
        """
        let processes = MemoryList.parse(text) { $0 == 512 ? 3 << 30 : nil }
        #expect(processes.count == 2)
        #expect(processes[1].bytes == Int64(3 << 30))
        #expect(processes[0] == ProcessMemory(bytes: 21392 * 1024, elapsed: 5 * 86_400 + 2 * 3600 + 51 * 60 + 30, executable: "/sbin/launchd"))
        #expect(processes[1].elapsed == 12 * 60 + 5)
        #expect(processes[1].executable.hasSuffix("Slack Helper (Renderer)"))
        #expect(MemoryList.elapsedSeconds("1:02:03") == 3723)
        #expect(MemoryList.elapsedSeconds("x") == nil)
    }

    /// メモリもアプリごとにまとめて足し、起動時刻はまとめた中で一番古いものにする（開いたまま忘れているセッションを見つけるため）
    @Test func groupsMemoryByApp() {
        let processes = [
            ProcessMemory(bytes: 300, elapsed: 60, executable: "/Users/me/.local/bin/claude"),
            ProcessMemory(bytes: 200, elapsed: 4 * 86_400, executable: "/Users/me/.local/bin/claude"),
            ProcessMemory(bytes: 400, elapsed: 120, executable: "/Applications/Slack.app/Contents/MacOS/Slack"),
        ]
        let consumers = SystemLoad.MemoryConsumer.consumers(from: processes, now: Self.now) { _ in "Slack" }
        #expect(consumers.map(\.name) == ["claude", "Slack"])
        #expect(consumers[0].bytes == 500)
        #expect(consumers[0].startDate == Self.now.addingTimeInterval(-4 * 86_400))
        #expect(consumers[1].bundlePath == "/Applications/Slack.app")
    }

    /// メモリを使っているアプリは、メモリの要確認のときだけ読む（毎分 ps を2回走らせない）
    @Test func readsMemoryListOnlyForMemoryProblems() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let memoryList = StubMemoryList(processes: [ProcessMemory(bytes: 1 << 30, elapsed: 60, executable: "claude")])
        let source = { (memory: SystemLoad.Memory) in
            SystemLoadSource(
                processList: StubProcessList(),
                memoryList: memoryList,
                readings: { SystemReadings(coreCount: 10, loadAverage: 1, thermalState: .nominal, memoryPressure: .normal, memory: memory) },
                history: LoadHistory(fileURL: directory.appending(path: "load.json")),
                now: { Self.now }
            )
        }
        let swapping = SystemLoad.Memory(physicalBytes: 32 << 30, swapUsedBytes: 27 << 30, swapTotalBytes: 28 << 30, lastJetsamDate: nil)
        let filling = try #require(try await source(swapping).items().first)
        #expect(filling.status.isAbnormal)
        guard case .systemLoad(let load) = filling.detail else {
            Issue.record("not a system load item")
            return
        }
        #expect(load.memoryConsumers.map(\.name) == ["claude"])
        let normal = try #require(try await source(Self.normalMemory).items().first)
        guard case .systemLoad(let normalLoad) = normal.detail else {
            Issue.record("not a system load item")
            return
        }
        #expect(normalLoad.memoryConsumers.isEmpty)
        #expect(memoryList.readCount == 1)
    }

    /// いつから: 基準の半分を下回った記録の次から。上下しても1回だけの谷では途切れない
    @Test func sinceDate() {
        let history = Self.history(minutes: 60) { minutesAgo in
            switch minutesAgo {
            case ..<20: 60
            case 20: 30
            case 21..<40: 60
            default: 1
            }
        }
        #expect(LoadCheck.sinceDate(of: "Reel", in: history) == Self.now.addingTimeInterval(-39 * 60))
    }

    /// 理由に数値を入れない。数値が変わるたびに状態が変わって通知が出てしまう
    @Test func reasonIsStable() {
        let first = Self.history(minutes: 30) { _ in 60 }
        let second = Self.history(minutes: 30) { _ in 90 }
        #expect(LoadCheck.findings(in: Self.load(history: first), now: Self.now).first?.status == LoadCheck.findings(in: Self.load(history: second), now: Self.now).first?.status)
    }

    // MARK: - 記録

    /// 間を置かずに呼ばれたら最後の1件を置き換え、24時間より古い記録と上位より下のアプリは捨てる。起動し直しても残る
    @Test func historyKeepsOneSamplePerMinute() async throws {
        let directory = try TemporaryDirectory()
        let fileURL = directory.url.appending(path: "Breaker/load-history.json")
        let history = LoadHistory(fileURL: fileURL)
        let consumers = (0..<8).map { LoadSample.Consumer(name: "App \($0)", cpuPercent: 0.01) }
        _ = await history.record(LoadSample(date: Self.now.addingTimeInterval(-25 * 3600), cpuPercent: 0.1, consumers: []))
        _ = await history.record(LoadSample(date: Self.now.addingTimeInterval(-60), cpuPercent: 0.2, consumers: []))
        _ = await history.record(LoadSample(date: Self.now.addingTimeInterval(-50), cpuPercent: 0.3, consumers: []))
        let samples = await history.record(LoadSample(date: Self.now, cpuPercent: 0.4, consumers: consumers))
        #expect(samples.map(\.cpuPercent) == [0.3, 0.4])
        #expect(samples.last?.consumers.count == LoadHistory.consumerLimit)

        // ファイルに書くのは `saveInterval` ごとに間引くので、最後に書いた時点（0.2 の記録）までが残っている
        let reopened = LoadHistory(fileURL: fileURL)
        let restored = await reopened.record(LoadSample(date: Self.now.addingTimeInterval(60), cpuPercent: 0.5, consumers: []))
        #expect(restored.map(\.cpuPercent) == [0.2, 0.5])
        _ = await reopened.record(LoadSample(date: Self.now.addingTimeInterval(LoadHistory.saveInterval + 60), cpuPercent: 0.6, consumers: []))
        let saved = await LoadHistory(fileURL: fileURL).record(LoadSample(date: Self.now.addingTimeInterval(LoadHistory.saveInterval + 120), cpuPercent: 0.7, consumers: []))
        #expect(saved.map(\.cpuPercent) == [0.2, 0.5, 0.6, 0.7])
    }

    // MARK: - 書式

    /// Mac 全体の CPU はアクティビティモニタ下部と同じく全体比で見せ、10 コアで 420（1コア＝100）は 42% と書く
    @Test func summary() {
        let load = SystemLoad(
            cpuPercent: 420,
            coreCount: 10,
            loadAverage: 12.34,
            thermalState: .nominal,
            memoryPressure: .normal,
            memory: Self.normalMemory,
            consumers: [SystemLoad.Consumer(name: "Xcode", bundlePath: nil, cpuPercent: 200)],
            memoryConsumers: [],
            history: []
        )
        let english = Locale(identifier: "en_US")
        #expect(load.summary(locale: english) == "CPU 42% · Xcode")
    }
}

/// 他のテストの部品と名前がぶつからないよう、このテストの中に入れる
extension SystemLoadTests {
    struct StubProcessList: ProcessListReading {
        func read() async throws -> [ProcessUsage] {
            []
        }
    }

    final class StubMemoryList: MemoryListReading {
        private let processes: [ProcessMemory]
        private let count = Mutex(0)

        init(processes: [ProcessMemory]) {
            self.processes = processes
        }

        var readCount: Int {
            count.withLock { $0 }
        }

        func read() async throws -> [ProcessMemory] {
            count.withLock { $0 += 1 }
            return processes
        }
    }
}
