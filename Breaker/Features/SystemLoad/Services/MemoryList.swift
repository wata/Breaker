import Foundation

/// `ps` の1行のメモリ
struct ProcessMemory: Hashable, Sendable {
    let residentBytes: Int64
    /// 起動してからの秒数
    let elapsed: TimeInterval
    let executable: String
}

protocol MemoryListReading: Sendable {
    func read() async throws -> [ProcessMemory]
}

/**
 全ユーザーのプロセスのメモリ（常駐サイズ）と起動からの時間を `ps` で読む。
 起動時刻の `lstart` は利用者の言語で曜日や日付の形が変わるので、言語に依らない `etime`（経過時間）を読む
 */
struct MemoryList: MemoryListReading {
    private let shell: any ShellRunning

    init(shell: any ShellRunning = ShellRunner()) {
        self.shell = shell
    }

    func read() async throws -> [ProcessMemory] {
        let output = try await shell.run("/bin/ps", arguments: ["-Ao", "rss=,etime=,comm="], timeout: .seconds(10))
        return Self.parse(output.stdout)
    }

    /// `rss` は KiB。実行ファイルのパスには空白が入るので、前の2列だけを区切り、残りをまるごとパスにする
    static func parse(_ text: String) -> [ProcessMemory] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard
                fields.count == 3,
                let kibibytes = Int64(fields[0]),
                let elapsed = elapsedSeconds(String(fields[1]))
            else {
                return nil
            }
            return ProcessMemory(residentBytes: kibibytes * 1024, elapsed: elapsed, executable: String(fields[2]))
        }
    }

    /// `etime` の `[[dd-]hh:]mm:ss`
    static func elapsedSeconds(_ text: String) -> TimeInterval? {
        let dayParts = text.split(separator: "-")
        let days = dayParts.count == 2 ? Int(dayParts[0]) : 0
        let clock = (dayParts.last ?? "").split(separator: ":").map { Int($0) }
        guard
            dayParts.count <= 2,
            let days,
            (2...3).contains(clock.count),
            clock.allSatisfy({ $0 != nil })
        else {
            return nil
        }
        let seconds = clock.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return TimeInterval(days * 86_400 + seconds)
    }
}

extension SystemLoad.MemoryConsumer {
    /// CPU と同じまとめ方（`ProcessList.groupedByApp`）で、使っている順に並べる。起動時刻はまとめた中で一番古いもの
    static func consumers(
        from processes: [ProcessMemory],
        now: Date,
        bundleName: (String) -> String? = ProcessList.bundleName
    ) -> [SystemLoad.MemoryConsumer] {
        ProcessList.groupedByApp(processes, executable: \.executable, bundleName: bundleName)
            .map { name, processes in
                SystemLoad.MemoryConsumer(
                    name: name,
                    bundlePath: ProcessList.heaviestBundlePath(of: processes, executable: \.executable) { Double($0.residentBytes) },
                    residentBytes: processes.reduce(0) { $0 + $1.residentBytes },
                    startDate: processes.map(\.elapsed).max().map { now.addingTimeInterval(-$0) }
                )
            }
            .sorted { lhs, rhs in
                if lhs.residentBytes == rhs.residentBytes {
                    lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    lhs.residentBytes > rhs.residentBytes
                }
            }
    }
}
