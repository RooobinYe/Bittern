//
//  TradingViewTradingHours.swift
//  Bittern
//
//  Exchange calendars already read. Every quote carries its exchange's hours
//  in full and quotes are read every second, while the hours change a few
//  times a year and the trading day once a day, so each is worked out once
//  and kept until it changes.
//

import Foundation

/// One exchange's calendar, with the trading days last looked up in it.
final class TradingViewTradingHours {
    private let calendar: TradingViewSessionCalendar
    private var current: TradingViewSessionCalendar.LatestTradingDay?
    /// By when prices traded. Prices of rarely traded symbols can be days
    /// old, so a few are kept.
    private var traded: [TradingViewSessionCalendar.LatestTradingDay] = []

    private static let maximumTraded = 8

    init(calendar: TradingViewSessionCalendar) {
        self.calendar = calendar
    }

    /// The trading day under way at `now`, or else the latest one that has
    /// started, with the overnight session after it. Nil for an asset that
    /// trades around the clock.
    func latestTradingDay(startedBy now: Date) -> HoldingMarketSession? {
        guard !calendar.tradesAroundTheClock else { return nil }
        if let current, current.contains(now) { return current.day }
        let latest = calendar.latestTradingDay(startedBy: now)
        current = latest
        return latest.day
    }

    /// When a regular-session price that TradingView stamps `time` traded.
    /// Out of session TradingView stamps the close with the end of the whole
    /// trading day; the price itself is the regular close, so it is moved to
    /// the session's last second, where it belongs to the last bar.
    func regularTradeTime(for time: Date) -> Date {
        guard !calendar.tradesAroundTheClock else { return time }
        let latest: TradingViewSessionCalendar.LatestTradingDay
        if let known = traded.first(where: { $0.contains(time) }) {
            latest = known
        } else {
            latest = calendar.latestRegularSession(startedBy: time)
            if traded.count == Self.maximumTraded { traded.removeFirst() }
            traded.append(latest)
        }
        guard let day = latest.day, time >= day.regularEnd else { return time }
        return day.regularEnd.addingTimeInterval(-1)
    }
}

/// The calendars of the exchanges quotes have come from.
final class TradingViewTradingHoursCache {
    private struct Entry {
        let timeZone: String?
        let subsessions: JSONValue?
        let holidays: String?
        let hours: TradingViewTradingHours
    }

    private var entries: [Entry] = []

    /// More exchanges than a portfolio spans; hours that were replaced leave.
    private static let maximumEntries = 16

    /// The calendar for hours as TradingView publishes them. Throws when they
    /// can't be read; see `TradingViewSessionCalendar`.
    func hours(
        timeZone: String?,
        subsessions: JSONValue?,
        holidays: String?
    ) throws -> TradingViewTradingHours {
        if let entry = entries.first(where: {
            $0.timeZone == timeZone && $0.holidays == holidays && $0.subsessions == subsessions
        }) {
            return entry.hours
        }
        let hours = TradingViewTradingHours(
            calendar: try TradingViewSessionCalendar(
                timeZone: timeZone,
                subsessions: subsessions,
                holidays: holidays
            )
        )
        if entries.count == Self.maximumEntries { entries.removeFirst() }
        entries.append(Entry(timeZone: timeZone, subsessions: subsessions, holidays: holidays, hours: hours))
        return hours
    }
}
