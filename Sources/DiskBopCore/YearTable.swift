//
//  YearTable.swift
//  DiskBop
//

import Foundation

/// Which calendar year a timestamp falls in, without asking Foundation.
///
/// `Calendar.component(.year:)` costs about 300 nanoseconds. That is nothing
/// once and 300 milliseconds over a million files, which is what the strata
/// pass does — it was the single slowest thing in the app, and it was spent
/// re-deriving the same hundred and thirty boundaries a million times.
///
/// So the boundaries are asked for once, from the real calendar in the real
/// time zone, and every file after that is a comparison or two against an
/// array. The answers are identical, including across a change of time zone,
/// because the table is built from the same calendar the slow path used.
public struct YearTable: Sendable {

    /// The span worth tabulating. A file dated outside it falls back to the
    /// calendar, which is correct and rare.
    ///
    /// It ends in 2068 because that is where a timestamp counted in seconds
    /// from 2001 stops fitting in the 32 bits the index keeps it in. A date
    /// beyond that arrives clamped, and is answered by the slow path.
    public static let firstYear = 1970
    public static let lastYear = 2068

    /// The start of each year in the table, in seconds since the reference
    /// date, ascending.
    private let starts: [Int32]
    /// Which year each whole day belongs to, as an offset from `base`, or
    /// `boundary` for the one day a year that a year begins on — those are
    /// answered by comparing against `starts`, because a day in one time zone
    /// straddles the new year in another.
    private let yearByDay: [UInt8]
    /// The month each whole day falls in, 1 to 12, or `boundary` on a day a
    /// month begins. Same trick as the years, same reason: a calendar call per
    /// file is eighty milliseconds a million.
    private let monthByDay: [UInt8]
    private let firstDay: Int
    private let calendar: Calendar

    static let boundary = UInt8.max
    private static let secondsPerDay = 86_400

    /// The first year the table actually holds, which is where a start date
    /// that did not fit in 32 bits has been dropped from the front.
    private let base: Int

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
        var base = Self.firstYear
        var starts: [Int32] = []
        starts.reserveCapacity(Self.lastYear - Self.firstYear + 1)
        for year in Self.firstYear...Self.lastYear {
            guard let date = calendar.date(from: DateComponents(year: year, month: 1, day: 1))
            else { continue }
            if starts.isEmpty { base = year }
            let seconds = date.timeIntervalSinceReferenceDate
            guard seconds > Double(Int32.min), seconds < Double(Int32.max) else { continue }
            starts.append(Int32(seconds))
        }
        self.starts = starts
        self.base = base

        // A day is the unit because it is one integer division away from a
        // timestamp, and because there are only 36,000 of them in the span:
        // the whole table is 36 kB and turns the lookup into an array read.
        let firstDay = Self.day(of: starts.first ?? 0)
        let lastDay = Self.day(of: starts.last ?? 0)
        var byDay = [UInt8](repeating: Self.boundary, count: max(1, lastDay - firstDay + 1))
        for (offset, start) in starts.enumerated() {
            let startDay = Self.day(of: start) - firstDay
            let endDay = offset + 1 < starts.count
                ? Self.day(of: starts[offset + 1]) - firstDay
                : byDay.count
            guard startDay >= 0, startDay < byDay.count else { continue }
            // The day a year starts on is left as a boundary: which year it is
            // depends on the time of day.
            for day in (startDay + 1)..<min(endDay, byDay.count) {
                byDay[day] = UInt8(min(offset, Int(Self.boundary) - 1))
            }
        }
        self.yearByDay = byDay

        self.monthByDay = Self.months(
            calendar: calendar,
            base: base,
            firstDay: firstDay,
            days: byDay.count
        )
        self.firstDay = firstDay
    }

    /// Which month each day belongs to, built the same way the years are.
    private static func months(
        calendar: Calendar,
        base: Int,
        firstDay: Int,
        days: Int
    ) -> [UInt8] {
        var byDayMonth = [UInt8](repeating: Self.boundary, count: days)
        var month = DateComponents()
        for year in base...lastYear {
            for number in 1...12 {
                month.year = year
                month.month = number
                guard let start = calendar.date(from: month) else { continue }
                let seconds = start.timeIntervalSinceReferenceDate
                guard seconds > Double(Int32.min), seconds < Double(Int32.max) else { continue }
                let startDay = Self.day(of: Int32(seconds)) - firstDay
                guard startDay >= 0, startDay < days else { continue }
                let next = calendar.date(byAdding: .month, value: 1, to: start)
                let endDay = next.map {
                    Self.day(of: Int32($0.timeIntervalSinceReferenceDate)) - firstDay
                } ?? days
                for day in (startDay + 1)..<min(endDay, days) {
                    byDayMonth[day] = UInt8(number)
                }
            }
        }
        return byDayMonth
    }

    /// Year × 12 + month, which is how the roll keys its bars.
    public func monthKey(of stamp: Int32) -> Int {
        let day = Self.day(of: stamp) - firstDay
        if day >= 0, day < monthByDay.count, day < yearByDay.count {
            let month = monthByDay[day]
            let year = yearByDay[day]
            if month != Self.boundary, year != Self.boundary {
                return (base + Int(year)) * 12 + Int(month)
            }
        }
        let date = Date(timeIntervalSinceReferenceDate: TimeInterval(stamp))
        let parts = calendar.dateComponents([.year, .month], from: date)
        return (parts.year ?? 0) * 12 + (parts.month ?? 1)
    }

    /// Whole days since the reference date, rounding towards the past so that
    /// a stamp before 2001 lands in the day it belongs to.
    static func day(of stamp: Int32) -> Int {
        let seconds = Int(stamp)
        let day = seconds / secondsPerDay
        return seconds < 0 && !seconds.isMultiple(of: secondsPerDay) ? day - 1 : day
    }

    /// The year `stamp` falls in.
    ///
    /// The first guess is arithmetic and is right or one out, so this is
    /// typically two comparisons and no division of anybody's time.
    public func year(of stamp: Int32) -> Int {
        let day = Self.day(of: stamp) - firstDay
        if day >= 0, day < yearByDay.count {
            let offset = yearByDay[day]
            if offset != Self.boundary { return base + Int(offset) }
        }
        return slowYear(of: stamp)
    }

    /// The day table itself, for a pass that is going to ask a million times.
    ///
    /// `year(of:)` is the right shape for one question and the wrong shape for
    /// a million: every call reaches the array's buffer again and then does the
    /// same arithmetic to turn a year into a band. This hands the buffer over
    /// for the length of one pass with that arithmetic already folded in, so a
    /// caller's inner loop is a shift, a subtraction and a byte. It was 2.3 ms
    /// of the strata pass's 6.
    ///
    /// A day marked `YearTable.boundary` is one a year begins on, where the
    /// answer depends on the time of day — those, and anything off the end of
    /// the table, still go through `year(of:)`.
    func withDaysBanded<R>(
        _ body: (_ bands: UnsafeBufferPointer<UInt8>, _ firstDay: Int, _ offset: Int) -> R
    ) -> R {
        yearByDay.withUnsafeBufferPointer { body($0, firstDay, base - Self.firstYear) }
    }

    /// The comparison path: used for the one day a year a year starts on, and
    /// for anything outside the table.
    private func slowYear(of stamp: Int32) -> Int {
        guard let first = starts.first, let last = starts.last, stamp >= first else {
            return calendar.component(
                .year, from: Date(timeIntervalSinceReferenceDate: TimeInterval(stamp))
            )
        }
        guard stamp < last else {
            return calendar.component(
                .year, from: Date(timeIntervalSinceReferenceDate: TimeInterval(stamp))
            )
        }
        // 2001 is the reference year, and a year is 365.2425 days.
        var index = Int(Double(stamp) / 31_556_952.0) + (2001 - base)
        index = min(max(index, 0), starts.count - 1)
        while index > 0, starts[index] > stamp { index -= 1 }
        while index + 1 < starts.count, starts[index + 1] <= stamp { index += 1 }
        return base + index
    }
}
