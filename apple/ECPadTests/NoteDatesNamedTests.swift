import XCTest

/// 2026-11-14: `NoteDates.named` checks the name's first bytes before running its regex (most
/// note names are not dated, and every list asks it of every note). Same answers as the regex.
final class NoteDatesNamedTests: XCTestCase {
    /// The regex as it was before the byte check, as the reference.
    private func referenceNamed(_ path: String, calendar: Calendar) -> Date? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let match = name.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[ -].*)?/#),
              let year = Int(match.1), let month = Int(match.2), let day = Int(match.3), year > 0 else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let date = gregorian.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let actual = gregorian.dateComponents([.year, .month, .day], from: date)
        guard actual.year == year, actual.month == month, actual.day == day else { return nil }
        return date
    }

    func testDatedNamesMatchTheRegexAlone() {
        let names = ["2026-11-14.md", "2026-11-14 Standup.md", "2026-11-14-standup.md", "Journal/2026-02-30.md", "2026-13-01.md",
                     "0000-01-01.md", "2026-1-14.md", "2026-11-1.md", "20261114.md", "2026-11-14x.md", "x2026-11-14.md",
                     "２０２６-11-14.md", "2026\u{0301}-11-14.md", "2026-11-14\u{0301}.md", "2026-11-14\u{00A0}x.md", "2026–11–14.md",
                     "note.md", "", "2026-11-14 ", "Folder 2026-11-14/note.md", "2026-11-14.md.md", "١٢٣٤-11-14.md", "2026-11-14\nx.md"]
        for calendar in [Calendar.current, { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Tokyo")!; return c }()] {
            for name in names {
                XCTAssertEqual(NoteDates.named(path: name, calendar: calendar), referenceNamed(name, calendar: calendar), name.debugDescription)
            }
        }
    }

    /// 1,000 undated and 1,000 dated names, regex alone against the byte check first (printed).
    func testByteCheckCost() {
        let undated = (0..<1_000).map { "Imported/Area \($0 % 6)/note-\($0).md" }
        let dated = (0..<1_000).map { String(format: "Journal/2026-%02d-%02d Standup.md", $0 % 12 + 1, $0 % 28 + 1) }
        func ms(_ body: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        var sink = 0
        for (name, paths) in [("undated", undated), ("dated", dated)] {
            let regex = (0..<3).map { _ in ms { for path in paths where referenceNamed(path, calendar: .current) != nil { sink += 1 } } }.min()!
            let checked = (0..<3).map { _ in ms { for path in paths where NoteDates.named(path: path) != nil { sink += 1 } } }.min()!
            print(String(format: "PERF named-1000-%@-regex %.2f", name, regex))
            print(String(format: "PERF named-1000-%@-checked %.2f", name, checked))
        }
        XCTAssertEqual(sink, 6_000, "every dated name parses, no undated one does")
    }
}
