//
//  YearTableTests.swift
//  DiskBopCoreTests
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Years without Foundation")
struct YearTableTests {

    /// The table exists to be faster, not different: every answer has to match
    /// the calendar it was built from, including the awkward instants.
    @Test("Every answer matches the calendar it came from")
    func agreesWithTheCalendar() {
        let calendar = Calendar.current
        let table = YearTable(calendar: calendar)

        var stamps: [Int32] = [0, 1, -1, Int32.min, Int32.max, Inventory.unknownDate]
        // New Year, one second either side of it, in a spread of years.
        for year in [1970, 1999, 2000, 2001, 2024, 2025, 2038, 2067] {
            guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1))
            else { continue }
            let seconds = start.timeIntervalSinceReferenceDate
            guard seconds > Double(Int32.min), seconds < Double(Int32.max) else { continue }
            stamps.append(contentsOf: [Int32(seconds) - 1, Int32(seconds), Int32(seconds) + 1])
        }
        // And a scatter through the whole span.
        stamps.append(contentsOf: (0..<500).map { Int32(truncatingIfNeeded: $0 &* 4_211_311) })

        for stamp in stamps {
            let expected = calendar.component(
                .year, from: Date(timeIntervalSinceReferenceDate: TimeInterval(stamp))
            )
            #expect(table.year(of: stamp) == expected, "stamp \(stamp)")
        }
    }

    @Test("A calendar in another time zone gets that time zone's answer")
    func honoursTheTimeZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Pacific/Auckland"))
        let table = YearTable(calendar: calendar)

        // Midnight in Auckland on 1 January 2025 is still 2024 in UTC, and the
        // table must say what its own calendar says.
        let newYear = try #require(
            calendar.date(from: DateComponents(year: 2025, month: 1, day: 1))
        )
        let stamp = Int32(newYear.timeIntervalSinceReferenceDate)
        #expect(table.year(of: stamp) == 2025)
        #expect(table.year(of: stamp - 1) == 2024)
    }
}
