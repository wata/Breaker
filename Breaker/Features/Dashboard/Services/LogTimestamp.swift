import Foundation

/**
 ログの行の頭に書かれた日時。`2026-11-20 17:06:32`・`2026-11-20T17:06:32.123+09:00`・`[2026/11/20 17:06:32]` の形を読む。
 時差の書かれていない日時は、ジョブも同じ Mac の時計で書いたものとして `calendar` の時差で読む。
 行の頭だけを見るのは、本文に出てくる日付（「2026-01-01 以降のファイル」など）を書いた時刻と取り違えないため
 */
enum LogTimestamp {
    static func date(in line: Substring, calendar: Calendar = .current) -> Date? {
        guard
            let match = line.firstMatch(of: #/^\s*\[?(\d{4})[-\/](\d{2})[-\/](\d{2})[ T](\d{2}):(\d{2}):(\d{2})(?:[.,]\d+)?\s?(Z|[+-]\d{2}:?\d{2})?/#),
            let year = Int(match.1),
            let month = Int(match.2),
            let day = Int(match.3),
            let hour = Int(match.4),
            let minute = Int(match.5),
            let second = Int(match.6)
        else {
            return nil
        }
        let timeZone = match.7.flatMap(timeZone(of:)) ?? calendar.timeZone
        return calendar.date(from: DateComponents(timeZone: timeZone, year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }

    private static func timeZone(of designator: Substring) -> TimeZone? {
        guard designator != "Z" else {
            return TimeZone(secondsFromGMT: 0)
        }
        let digits = designator.dropFirst().filter(\.isNumber)
        guard
            digits.count == 4,
            let hours = Int(digits.prefix(2)),
            let minutes = Int(digits.suffix(2))
        else {
            return nil
        }
        let seconds = (hours * 60 + minutes) * 60
        return TimeZone(secondsFromGMT: designator.first == "-" ? -seconds : seconds)
    }
}
