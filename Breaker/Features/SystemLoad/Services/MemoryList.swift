import Foundation

/// `ps` の1行のメモリ
struct ProcessMemory: Hashable, Sendable {
    /// Activity Monitor の「メモリ」と同じ量。読めないプロセスは常駐サイズ
    let bytes: Int64
    /// 起動してからの秒数
    let elapsed: TimeInterval
    let executable: String
}

protocol MemoryListReading: Sendable {
    func read() async throws -> [ProcessMemory]
}

/**
 全ユーザーのプロセスのメモリと起動からの時間を `ps` で読む。
 起動時刻の `lstart` は利用者の言語で曜日や日付の形が変わるので、言語に依らない `etime`（経過時間）を読む。
 量は `phys_footprint`（Activity Monitor の「メモリ」）にする。`ps` の常駐サイズは圧縮やスワップに追い出した分を含まないので、
 スワップが溜まったときほど大きいプロセスが小さく見える。36 GB のスワップが満杯のとき、圧縮やスワップに 3 GB を抱えた
 lldb-rpc-server が一覧に出ず、claude が一番上に見えていた（2026-12-09）。
 他のユーザー（root）のプロセスは読めないので、それだけ常駐サイズで代わりにする
 */
struct MemoryList: MemoryListReading {
    private let shell: any ShellRunning

    init(shell: any ShellRunning = ShellRunner()) {
        self.shell = shell
    }

    func read() async throws -> [ProcessMemory] {
        let output = try await shell.run("/bin/ps", arguments: ["-Ao", "pid=,rss=,etime=,comm="], timeout: .seconds(10))
        return Self.parse(output.stdout, footprint: Self.footprint(of:))
    }

    /// `rss` は KiB。実行ファイルのパスには空白が入るので、前の3列だけを区切り、残りをまるごとパスにする
    static func parse(_ text: String, footprint: (pid_t) -> Int64?) -> [ProcessMemory] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard
                fields.count == 4,
                let pid = pid_t(fields[0]),
                let kibibytes = Int64(fields[1]),
                let elapsed = elapsedSeconds(String(fields[2]))
            else {
                return nil
            }
            return ProcessMemory(bytes: footprint(pid) ?? kibibytes * 1024, elapsed: elapsed, executable: String(fields[3]))
        }
    }

    /// 圧縮・スワップした分も含めた、プロセスが使っているメモリ。他のユーザーのプロセスや、読む間に終わったプロセスは nil
    static func footprint(of pid: pid_t) -> Int64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Int64(info.ri_phys_footprint) : nil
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
                    bundlePath: ProcessList.heaviestBundlePath(of: processes, executable: \.executable) { Double($0.bytes) },
                    bytes: processes.reduce(0) { $0 + $1.bytes },
                    startDate: processes.map(\.elapsed).max().map { now.addingTimeInterval(-$0) }
                )
            }
            .sorted { lhs, rhs in
                if lhs.bytes == rhs.bytes {
                    lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                } else {
                    lhs.bytes > rhs.bytes
                }
            }
    }
}
