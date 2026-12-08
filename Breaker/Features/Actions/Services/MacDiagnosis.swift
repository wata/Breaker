import Foundation

/**
 Mac 全体を AI に診断・最適化させる依頼文。Breaker の項目の状態に、押したときにだけ読む値（バッテリー・クラッシュの回数・古い DerivedData など）を足し、
 消す・止める前にバックアップを取らせる安全ルールを添える。Breaker 自身は何も消さず（削除ボタンは付けない、利用者の判断）、直すのは AI に任せる。
 本文は `AIPrompt` と同じく英語に固定する
 */
enum MacDiagnosis {
    /// 押したときにだけ読む値。毎分のチェックには要らず、読むのに数秒かかるもの（system_profiler）もある
    struct Facts: Hashable, Sendable {
        struct Battery: Hashable, Sendable {
            let cycleCount: Int?
            /// system_profiler の値のまま（`Good`・`Check Battery` など）
            let health: String?
            /// `78%`
            let maximumCapacity: String?
        }

        struct CrashCount: Hashable, Sendable {
            let process: String
            let count: Int
        }

        struct StaleBuild: Hashable, Sendable {
            let folder: String
            let workspace: String?
            let lastBuildDate: Date
        }

        let model: String
        let chip: String
        let osVersion: String
        let bootDate: Date?
        /// バッテリーの無い Mac（デスクトップ）は nil
        let battery: Battery?
        /// 多い順
        let crashes: [CrashCount]
        /// 古い順
        let staleBuilds: [StaleBuild]
    }

    /// クラッシュの報告を数える期間
    static let crashWindow: TimeInterval = 7 * 24 * 60 * 60
    /// 並べるクラッシュの種類の数。多いものだけで原因の見当は付く
    static let listedCrashCount = 10
    /// これより長くビルドしていない DerivedData は、消しても次のビルドで作り直されるだけなので片付けの候補にする
    static let staleBuildAge: TimeInterval = 14 * 24 * 60 * 60

    // MARK: - 依頼文

    /// Mac 全体の状態を見る種類。自動化（launchd・cron・フォルダアクション）と分けて、値をすべて載せる
    private static let stateKinds: Set<MonitoredItem.Kind> = [.network, .systemLoad, .storage, .display]

    static func make(
        items: [MonitoredItem],
        facts: Facts,
        now: Date = .now,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> String {
        var sections = [request]
        sections.append(section("Mac", lines: macLines(facts: facts, now: now)))
        sections += items
            .filter { stateKinds.contains($0.kind) }
            .map { item in
                section(AIPrompt.kindName(of: item), lines: AIPrompt.details(of: item, home: home, fileManager: fileManager))
            }
        let attention = items.filter { $0.isHomeItem && $0.status.isAbnormal && !stateKinds.contains($0.kind) }
        if !attention.isEmpty {
            sections.append(section("Automations that need attention", lines: attention.map(statusLine)))
        }
        let leftovers = items.filter { $0.status.reason == LaunchAgentSource.leftoverReason }
        if !leftovers.isEmpty {
            sections.append(section("launchd jobs left over from removed apps", lines: leftovers.map(statusLine)))
        }
        if !facts.crashes.isEmpty {
            sections.append(section("Crash reports in the last \(days(crashWindow)) days (by process)", lines: facts.crashes.map { "\($0.process): \($0.count)" }))
        }
        if !facts.staleBuilds.isEmpty {
            sections.append(section(
                "Xcode DerivedData not built in the last \(days(staleBuildAge)) days",
                lines: facts.staleBuilds.map { build in
                    "\(build.folder): last built \(build.lastBuildDate.formatted(.dateTime.year().month().day().locale(AIPrompt.english)))\(build.workspace.map { " (\($0))" } ?? "")"
                }
            ))
        }
        return sections.joined(separator: "\n\n")
    }

    private static let request = """
    \(AIPrompt.appDescription) collected the state of this Mac below. \
    Diagnose what makes this Mac slow or unstable, within what is safe for a regular user. Start read-only: check what you need, then list proposals \
    in three groups (no risk / needs my confirmation / for me to do by hand), and stop for my approval before changing anything.

    Safety rules:
    - Never change or stop SIP, FileVault, Gatekeeper, XProtect, the firewall, macOS security updates, or Apple's system daemons under /System/Library.
    - Don't delete personal data, sign-ins, cookies, the keychain, or the settings and memory folders of AI tools.
    - Tell apart a MacBook and a desktop, and Apple silicon and Intel, and only suggest settings that are safe for this Mac.
    - Prefer moving files to the Trash or a backup folder, or a tool's own clean command, over deleting them for good.
    - Before changing anything, back up what you change and write a restore script. Guard network and DNS changes so they revert automatically if the connection drops.
    - After applying, measure the same values again under the same conditions, compare before and after, and show how to restore.
    """

    private static func days(_ interval: TimeInterval) -> Int {
        Int(interval / 86_400)
    }

    private static func section(_ title: String, lines: [String]) -> String {
        "## \(title)\n" + lines.joined(separator: "\n")
    }

    private static func statusLine(of item: MonitoredItem) -> String {
        let status = [item.status.reason, item.status.note].compactMap { $0 }.joined(separator: ": ")
        return "\(item.name) (\(AIPrompt.kindName(of: item))): \(status)"
    }

    private static func macLines(facts: Facts, now: Date) -> [String] {
        var lines = [
            "Model: \(facts.model)",
            "Chip: \(facts.chip)",
            "macOS: \(facts.osVersion)",
        ]
        if let bootDate = facts.bootDate {
            let days = now.timeIntervalSince(bootDate) / 86_400
            lines.append("Up since: \(bootDate.formatted(.iso8601)) (\(days.formatted(.number.precision(.fractionLength(1)).locale(AIPrompt.english))) days)")
        }
        if let battery = facts.battery {
            let details = [
                battery.health.map { "condition \($0)" },
                battery.maximumCapacity.map { "maximum capacity \($0)" },
                battery.cycleCount.map { "\($0) cycles" },
            ]
            lines.append("Battery: \(details.compactMap { $0 }.joined(separator: ", "))")
        } else {
            lines.append("Battery: none (desktop Mac)")
        }
        return lines
    }

    // MARK: - 読み取り

    /**
     押したメインアクターの上で走らないよう、`@concurrent` で外に出す（報告と DerivedData のフォルダを同期で読むため）。
     system_profiler は数秒かかるので、その間にフォルダを読む
     */
    @concurrent
    static func readFacts(
        shell: any ShellRunning = ShellRunner(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = .now
    ) async -> Facts {
        async let battery = readBattery(shell: shell)
        let reportFolders = [
            home.appending(path: "Library/Logs/DiagnosticReports", directoryHint: .isDirectory),
            JetsamReports.directory,
        ]
        let crashes = crashCounts(in: reportFolders, now: now)
        let staleBuilds = staleBuilds(in: home.appending(path: "Library/Developer/Xcode/DerivedData", directoryHint: .isDirectory), now: now)
        return Facts(
            model: sysctlString("hw.model") ?? "unknown",
            chip: sysctlString("machdep.cpu.brand_string") ?? "unknown",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            bootDate: BootTime.current(),
            battery: await battery,
            crashes: crashes,
            staleBuilds: staleBuilds
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard
            sysctlbyname(name, nil, &size, nil, 0) == 0,
            size > 0
        else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// 読めなければ（デスクトップ・system_profiler の失敗）nil。シリアル番号などは依頼文に要らないので読まない
    private static func readBattery(shell: any ShellRunning) async -> Facts.Battery? {
        guard let output = try? await shell.run("/usr/sbin/system_profiler", arguments: ["SPPowerDataType", "-json"], timeout: .seconds(20)) else {
            return nil
        }
        return parseBattery(Data(output.stdout.utf8))
    }

    static func parseBattery(_ data: Data) -> Facts.Battery? {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let entries = root["SPPowerDataType"] as? [[String: Any]],
            let health = entries.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else {
            return nil
        }
        return Facts.Battery(
            cycleCount: health["sppower_battery_cycle_count"] as? Int,
            health: health["sppower_battery_health"] as? String,
            maximumCapacity: health["sppower_battery_health_maximum_capacity"] as? String
        )
    }

    /**
     クラッシュとハングの報告（`.ips`・`.crash`）を、名前の日時より前の部分（プロセス名）で数える。
     メモリ不足の終了（JetsamEvent）は負荷の項目が見ているので、統計の報告（Analytics）と合わせて数えない
     */
    static func crashCounts(in folders: [URL], now: Date, fileManager: FileManager = .default) -> [Facts.CrashCount] {
        let since = now.addingTimeInterval(-crashWindow)
        let reports: [URL] = folders.flatMap { folder in
            (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        let names: [String] = reports
            .filter { url in
                ["ips", "crash"].contains(url.pathExtension) && (modificationDate(of: url) ?? .distantPast) >= since
            }
            .map { processName(ofReport: $0.lastPathComponent) }
            .filter { !["JetsamEvent", "Analytics"].contains($0) }
        let counts: [Facts.CrashCount] = names
            .reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
            .map { Facts.CrashCount(process: $0.key, count: $0.value) }
        let sorted = counts.sorted { lhs, rhs in
            lhs.count == rhs.count ? lhs.process < rhs.process : lhs.count > rhs.count
        }
        return Array(sorted.prefix(listedCrashCount))
    }

    /// `node-2026-12-08-015532.000.ips` → `node`
    static func processName(ofReport fileName: String) -> String {
        if let range = fileName.firstRange(of: /-\d{4}-\d{2}-\d{2}-/) {
            String(fileName[..<range.lowerBound])
        } else {
            (fileName as NSString).deletingPathExtension
        }
    }

    /**
     最後のビルドは `Logs/Build/LogStoreManifest.plist`（ビルドのたびに書き直される）の更新時刻で見る。フォルダ自体の更新時刻は
     ビルドしても変わらないことがある。共有のキャッシュ（`ModuleCache.noindex` など）は info.plist が無いので数えない
     */
    static func staleBuilds(in derivedData: URL, now: Date, fileManager: FileManager = .default) -> [Facts.StaleBuild] {
        let folders = (try? fileManager.contentsOfDirectory(at: derivedData, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders
            .compactMap { folder -> Facts.StaleBuild? in
                let info = folder.appending(path: "info.plist")
                let manifest = folder.appending(path: "Logs/Build/LogStoreManifest.plist")
                guard let infoDate = modificationDate(of: info) else {
                    return nil
                }
                let lastBuildDate = modificationDate(of: manifest) ?? infoDate
                guard lastBuildDate < now.addingTimeInterval(-staleBuildAge) else {
                    return nil
                }
                let plist = (try? Data(contentsOf: info)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                return Facts.StaleBuild(folder: folder.lastPathComponent, workspace: plist?["WorkspacePath"] as? String, lastBuildDate: lastBuildDate)
            }
            .sorted { $0.lastBuildDate < $1.lastBuildDate }
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
