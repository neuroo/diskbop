//
//  WeatherTests.swift
//  DiskBopCoreTests
//
//  The acceptance criteria from docs/memory-drawer-weather-v4.md, one test
//  each.
//

import Foundation
import Testing
@testable import DiskBopCore

@Suite("Weather")
struct WeatherTests {

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Readings every `every` hours over `days`, losing `perDay` a day and
    /// **ending** at `endingAt` bytes free.
    ///
    /// Ending rather than starting, because the forecast divides the *latest*
    /// reading by the slope: a disk observed falling 10 GiB a day has ten days
    /// of room when it has 100 GiB left, whatever it had a week ago.
    private func log(
        endingAt available: Int64,
        losing perDay: Int64,
        overDays days: Double,
        every hours: Double = 1
    ) -> CapacityLog {
        var log = CapacityLog()
        var moment = start
        let end = start.addingTimeInterval(days * 86_400)
        while moment <= end {
            let remaining = end.timeIntervalSince(moment) / 86_400
            let room = available + Int64(Double(perDay) * remaining)
            _ = log.append(CapacityPoint(readAt: moment, available: room, total: 500 << 30))
            moment = moment.addingTimeInterval(hours * 3600)
        }
        return log
    }

    private func now(_ days: Double) -> Date { start.addingTimeInterval(days * 86_400) }

    @Test("ten gibibytes a day from a hundred reads as filling, about ten days")
    func fallingSteadily() {
        let gibibyte: Int64 = 1 << 30
        let readings = log(endingAt: 100 * gibibyte, losing: 10 * gibibyte, overDays: 8)
        let weather = Weather.forecast(from: readings, now: now(8))

        #expect(weather.band == .filling)
        #expect(weather.roomPhrase == "about 10 days")
        #expect(weather.sentence == "Filling up. About 10 days of room at this week's rate.")
        #expect(weather.band.symbolName == "cloud")
    }

    @Test("too few readings, or too short a span, says nothing")
    func notEnoughToSay() {
        // Eleven readings is one short of the floor.
        var eleven = CapacityLog()
        for index in 0..<11 {
            _ = eleven.append(CapacityPoint(
                readAt: start.addingTimeInterval(Double(index) * 7200),
                available: 100 << 30,
                total: 500 << 30
            ))
        }
        #expect(Weather.forecast(from: eleven, now: now(1)).band == .unknown)

        // Plenty of readings, but only twenty hours of them.
        let brief = log(endingAt: 100 << 30, losing: 10 << 30, overDays: 20.0 / 24, every: 0.5)
        #expect(brief.points.count > Weather.minimumReadings)
        #expect(Weather.forecast(from: brief, now: now(1)).band == .unknown)

        #expect(Weather.forecast(from: CapacityLog(), now: now(1)).band == .unknown)
    }

    @Test("a disk gaining room is clear, and claims no days")
    func risingIsClear() {
        let readings = log(endingAt: 50 << 30, losing: -5 << 30, overDays: 8)
        let weather = Weather.forecast(from: readings, now: now(8))
        #expect(weather.band == .clear)
        #expect(weather.daysOfRoom == nil)
        #expect(weather.sentence == "Clear. Room isn't shrinking at this week's rate.")
    }

    @Test("more than sixty days of room is clear, not filling")
    func slowLeakIsClear() {
        let readings = log(endingAt: 500 << 30, losing: 1 << 30, overDays: 8)
        #expect(Weather.forecast(from: readings, now: now(8)).band == .clear)
    }

    @Test("a week or less of room is filling fast")
    func nearlyFull() {
        let readings = log(endingAt: 20 << 30, losing: 10 << 30, overDays: 1.5, every: 0.5)
        let weather = Weather.forecast(from: readings, now: now(1.5))
        #expect(weather.band == .fillingFast)
        #expect(weather.band.symbolName == "cloud.rain")
    }

    @Test("a disk that is already low is filling fast whenever it is shrinking")
    func lowAndShrinking() {
        let readings = log(endingAt: 400 << 30, losing: 1 << 30, overDays: 8)
        #expect(Weather.forecast(from: readings, now: now(8)).band == .clear)
        #expect(Weather.forecast(from: readings, now: now(8), isLow: true).band == .fillingFast)
    }

    @Test("days are never written as zero")
    func daysAreNeverZero() {
        #expect(Weather(band: .fillingFast, daysOfRoom: 0.2).roomPhrase == "less than a day")
        #expect(Weather(band: .fillingFast, daysOfRoom: 1.2).roomPhrase == "about a day")
        #expect(Weather(band: .filling, daysOfRoom: 10.4).roomPhrase == "about 10 days")
        #expect(Weather(band: .filling, daysOfRoom: 10.6).roomPhrase == "about 11 days")
        #expect(Weather.unknown.roomPhrase == nil)
        #expect(Weather.unknown.sentence == nil)
    }

    @Test("a band has to hold for three readings before it is shown")
    func bandsDoNotFlicker() {
        var tracker = WeatherTracker(shown: Weather(band: .filling, daysOfRoom: 8.2))
        let fast = Weather(band: .fillingFast, daysOfRoom: 6.9)

        // Readings alternating between seven and eight days of room must not
        // make the card flip back and forth.
        #expect(tracker.update(fast).band == .filling)
        #expect(tracker.update(Weather(band: .filling, daysOfRoom: 8.1)).band == .filling)
        #expect(tracker.update(fast).band == .filling)
        #expect(tracker.update(fast).band == .filling)
        // Three in a row, and only now does it change.
        #expect(tracker.update(fast).band == .fillingFast)
    }

    @Test("the number only moves when it reads differently")
    func theNumberIsSteady() {
        var tracker = WeatherTracker(shown: Weather(band: .filling, daysOfRoom: 11.4))
        #expect(tracker.update(Weather(band: .filling, daysOfRoom: 11.45)).roomPhrase == "about 11 days")
        // Still eleven days, so nothing on screen changes.
        #expect(tracker.shown.daysOfRoom == 11.4)
        // Rounds to twelve now, so it moves.
        #expect(tracker.update(Weather(band: .filling, daysOfRoom: 11.6)).roomPhrase == "about 12 days")
    }

    @Test("a log thins, ages out and survives a round trip")
    func logKeeping() {
        var log = CapacityLog()
        var accepted = log.append(CapacityPoint(readAt: start, available: 10, total: 100))
        #expect(accepted)

        // Inside five minutes: not worth a second entry.
        accepted = log.append(CapacityPoint(
            readAt: start.addingTimeInterval(60), available: 9, total: 100
        ))
        #expect(!accepted)
        #expect(log.points.count == 1)

        accepted = log.append(CapacityPoint(
            readAt: start.addingTimeInterval(301), available: 9, total: 100
        ))
        #expect(accepted)

        // A clock that went backwards is not history.
        accepted = log.append(CapacityPoint(
            readAt: start.addingTimeInterval(-1000), available: 8, total: 100
        ))
        #expect(!accepted)

        // Thirty days of retention.
        _ = log.append(CapacityPoint(
            readAt: start.addingTimeInterval(31 * 86_400), available: 5, total: 100
        ))
        #expect(log.points.count == 1)

        let restored = CapacityLog(decoding: log.encoded())
        #expect(restored == log)
        // Anything unreadable is an empty log, never a refusal to start.
        #expect(CapacityLog(decoding: Data("not a log".utf8)).isEmpty)
        #expect(CapacityLog(decoding: Data()).isEmpty)
    }
}
