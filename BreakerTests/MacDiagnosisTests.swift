import Foundation
import Testing
@testable import Breaker

struct MacDiagnosisTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static let facts = MacDiagnosis.Facts(
        model: "Mac15,6",
        chip: "Apple M3 Pro",
        osVersion: "Version 27.2",
        bootDate: now.addingTimeInterval(-3 * 86_400),
        battery: .init(cycleCount: 325, health: "Check Battery", maximumCapacity: "78%"),
        crashes: [.init(process: "node", count: 4)],
        staleBuilds: [.init(folder: "Old-abc", workspace: "/Users/me/Old/Old.xcodeproj", lastBuildDate: now.addingTimeInterval(-30 * 86_400))]
    )

    /// 安全ルール・Mac の値・状態の項目・残骸・クラッシュ・古い DerivedData をすべて載せる
    @Test func promptCollectsEverything() {
        let leftover = MonitoredItem(
            key: "com.example.helper",
            name: "com.example.helper",
            status: LaunchAgentSource.leftoverStatus(executable: "/Library/Example/helper", home: URL(filePath: "/Users/me")),
            detail: .display(DisplaySetup(monitors: []))
        )
        let items = MonitoredItem.samples + [MonitoredItem.sampleDisplay, leftover]
        let prompt = MacDiagnosis.make(items: items, facts: Self.facts, now: Self.now)
        #expect(prompt.contains("Never change or stop SIP"))
        #expect(prompt.contains("Battery: condition Check Battery, maximum capacity 78%, 325 cycles"))
        #expect(prompt.contains("(3.0 days)"))
        #expect(prompt.contains("## external monitor check"))
        #expect(prompt.contains("30 Hz now, up to 60 Hz"))
        #expect(prompt.contains("## launchd jobs left over from removed apps"))
        #expect(prompt.contains("node: 4"))
        #expect(prompt.contains("Old-abc: last built"))
    }

    @Test func parsesBattery() throws {
        let json = #"{"SPPowerDataType":[{"sppower_battery_health_info":{"sppower_battery_cycle_count":325,"sppower_battery_health":"Good","sppower_battery_health_maximum_capacity":"92%"}},{"sppower_current_amperage":0}]}"#
        let battery = try #require(MacDiagnosis.parseBattery(Data(json.utf8)))
        #expect(battery == .init(cycleCount: 325, health: "Good", maximumCapacity: "92%"))
        // デスクトップの Mac にはバッテリーの節が無い
        #expect(MacDiagnosis.parseBattery(Data(#"{"SPPowerDataType":[{"sppower_current_amperage":0}]}"#.utf8)) == nil)
    }

    @Test func namesProcessOfReport() {
        #expect(MacDiagnosis.processName(ofReport: "node-2026-12-08-015532.000.ips") == "node")
        #expect(MacDiagnosis.processName(ofReport: "Google Chrome Helper-2026-12-01-101010.ips") == "Google Chrome Helper")
        #expect(MacDiagnosis.processName(ofReport: "odd.crash") == "odd")
    }

    /// 7日より前と JetsamEvent は数えず、多い順に並べる
    @Test func countsRecentCrashes() throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files: [(String, TimeInterval)] = [
            ("node-2026-12-08-000001.ips", -86_400),
            ("node-2026-12-07-000001.ips", -2 * 86_400),
            ("Xcode-2026-12-06-000001.ips", -3 * 86_400),
            ("Xcode-2026-11-01-000001.ips", -30 * 86_400),
            ("JetsamEvent-2026-12-08-000001.ips", -3600),
            ("notes.txt", -3600),
        ]
        for (name, age) in files {
            let url = folder.appending(path: name)
            try Data().write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Self.now.addingTimeInterval(age)], ofItemAtPath: url.path(percentEncoded: false))
        }
        #expect(MacDiagnosis.crashCounts(in: [folder], now: Self.now) == [.init(process: "node", count: 2), .init(process: "Xcode", count: 1)])
    }

    /// 最後のビルドはマニフェストの日付で見る。info.plist の無い共有キャッシュは数えない
    @Test func findsStaleBuilds() throws {
        let derivedData = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: derivedData) }
        let fileManager = FileManager.default
        func makeBuild(_ name: String, built age: TimeInterval?) throws {
            let folder = derivedData.appending(path: name)
            try fileManager.createDirectory(at: folder.appending(path: "Logs/Build"), withIntermediateDirectories: true)
            let info = folder.appending(path: "info.plist")
            try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": "/w/\(name).xcodeproj"], format: .xml, options: 0).write(to: info)
            try fileManager.setAttributes([.modificationDate: Self.now.addingTimeInterval(-60 * 86_400)], ofItemAtPath: info.path(percentEncoded: false))
            guard let age else { return }
            let manifest = folder.appending(path: "Logs/Build/LogStoreManifest.plist")
            try Data().write(to: manifest)
            try fileManager.setAttributes([.modificationDate: Self.now.addingTimeInterval(age)], ofItemAtPath: manifest.path(percentEncoded: false))
        }
        try makeBuild("Recent-a", built: -86_400)
        try makeBuild("Old-b", built: -20 * 86_400)
        try makeBuild("NeverBuilt-c", built: nil)
        try fileManager.createDirectory(at: derivedData.appending(path: "ModuleCache.noindex"), withIntermediateDirectories: true)

        let stale = MacDiagnosis.staleBuilds(in: derivedData, now: Self.now)
        #expect(stale.map(\.folder) == ["NeverBuilt-c", "Old-b"])
        #expect(stale.last?.workspace == "/w/Old-b.xcodeproj")
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MacDiagnosisTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
