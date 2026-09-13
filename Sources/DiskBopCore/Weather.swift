//
//  Weather.swift
//  DiskBopCore
//

import Foundation

/// What the last week of capacity readings says about the next one.
///
/// A disk that will be full next week matters more than one that is 78% used
/// today, and the readings to say so are already being taken. Everything here
/// is a pure function of those readings: no timer, no I/O, and — deliberately
/// — no advice. "Filling fast" is a fact about a slope. What to do about it is
/// the owner's decision.
///
/// The forecast is a straight line through a week of points, which is a weak
/// model, and the wording never pretends otherwise: every sentence says *at
/// this week's rate*.
public struct Weather: Sendable, Equatable {

    public enum Band: String, Sendable, Equatable, CaseIterable {
        /// Not enough readings to say anything. The card stays as it was.
        case unknown
        case clear
        case filling
        case fillingFast

        public var title: String {
            switch self {
            case .unknown: "Not enough readings yet"
            case .clear: "Clear"
            case .filling: "Filling up"
            case .fillingFast: "Filling fast"
            }
        }

        public var symbolName: String? {
            switch self {
            case .unknown: nil
            case .clear: "sun.max"
            case .filling: "cloud"
            case .fillingFast: "cloud.rain"
            }
        }
    }

    public let band: Band
    /// Days of room left at the fitted rate. `nil` when the slope is flat or
    /// rising, which is most of the time on most disks.
    public let daysOfRoom: Double?

    public static let unknown = Self(band: .unknown, daysOfRoom: nil)

    // MARK: - The forecast

    /// A forecast exists only with enough readings over enough time. Twelve
    /// points across a day is the floor; below it a line through the noise of
    /// one afternoon would say whatever the afternoon happened to say.
    public static let minimumReadings = 12
    public static let minimumSpan: TimeInterval = 86_400
    public static let windowDays = 7.0

    public static func forecast(
        from log: CapacityLog,
        now: Date = Date(),
        isLow: Bool = false
    ) -> Self {
        let points = log.window(days: windowDays, now: now)
        guard points.count >= minimumReadings,
              let first = points.first, let last = points.last,
              last.readAt.timeIntervalSince(first.readAt) >= minimumSpan,
              let slope = slopePerDay(points) else {
            return .unknown
        }

        // A disk with more room than it had is not filling.
        guard slope < 0 else { return Self(band: .clear, daysOfRoom: nil) }

        let days = Double(last.available) / -slope
        if days <= 7 || isLow { return Self(band: .fillingFast, daysOfRoom: days) }
        if days <= 60 { return Self(band: .filling, daysOfRoom: days) }
        return Self(band: .clear, daysOfRoom: days)
    }

    /// Least squares on (days, bytes available). Returns bytes per day, or
    /// `nil` when every reading landed at the same instant.
    static func slopePerDay(_ points: [CapacityPoint]) -> Double? {
        guard points.count >= 2 else { return nil }
        let origin = points[0].readAt.timeIntervalSinceReferenceDate
        var sumX = 0.0, sumY = 0.0, sumXY = 0.0, sumXX = 0.0
        for point in points {
            let days = (point.readAt.timeIntervalSinceReferenceDate - origin) / 86_400
            let bytes = Double(point.available)
            sumX += days
            sumY += bytes
            sumXY += days * bytes
            sumXX += days * days
        }
        let count = Double(points.count)
        let denominator = count * sumXX - sumX * sumX
        guard abs(denominator) > .ulpOfOne else { return nil }
        return (count * sumXY - sumX * sumY) / denominator
    }

    // MARK: - Words

    /// "about 11 days", "about a day", "less than a day". Never "0 days":
    /// a disk with hours left should not be reported as already full.
    public var roomPhrase: String? {
        guard let daysOfRoom else { return nil }
        if daysOfRoom < 1 { return "less than a day" }
        if daysOfRoom < 1.5 { return "about a day" }
        return "about \(Int(daysOfRoom.rounded())) days"
    }

    public var sentence: String? {
        switch band {
        case .unknown:
            return nil
        case .clear:
            return "Clear. Room isn't shrinking at this week's rate."
        case .filling, .fillingFast:
            guard let roomPhrase else { return band.title + "." }
            return "\(band.title). \(roomPhrase.capitalizedFirst) of room at this week's rate."
        }
    }
}

private extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}

/// Keeps the line on the card still.
///
/// A forecast recomputed every five minutes will cross a band edge and come
/// back, and a card that flips between "Filling up" and "Filling fast" reads
/// as broken rather than as precise. A band has to hold for three readings
/// before it is shown, and the day figure only moves when its *rounded* value
/// does — so a disk hovering between 7.4 and 7.6 days reads "about 7 days"
/// throughout.
public struct WeatherTracker: Sendable, Equatable {

    public static let confirmations = 3

    public private(set) var shown: Weather
    private var candidate: Weather.Band
    private var streak: Int

    public init(shown: Weather = .unknown) {
        self.shown = shown
        self.candidate = shown.band
        self.streak = Self.confirmations
    }

    /// Feeds in a freshly computed forecast and returns what to display.
    @discardableResult
    public mutating func update(_ forecast: Weather) -> Weather {
        if forecast.band == shown.band {
            candidate = forecast.band
            streak = Self.confirmations
            // Same band: the number may move, but only when it reads
            // differently.
            if forecast.roomPhrase != shown.roomPhrase { shown = forecast }
            return shown
        }
        if forecast.band == candidate {
            streak += 1
        } else {
            candidate = forecast.band
            streak = 1
        }
        if streak >= Self.confirmations { shown = forecast }
        return shown
    }
}
