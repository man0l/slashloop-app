import SwiftUI

/// The time zone the app shows days and times in: the one picked in Settings
/// (say the US one the posts are planned for), or the iPhone's own.
enum AppTime {
    /// UserDefaults key; empty or missing means the iPhone's time zone.
    static let key = "timeZone"

    /// US zones first in the picker, since that's where most posts are planned for.
    static let suggested = [
        "America/New_York", "America/Chicago", "America/Denver", "America/Phoenix",
        "America/Los_Angeles", "America/Anchorage", "Pacific/Honolulu",
    ]

    static var zone: TimeZone { zone(for: UserDefaults.standard.string(forKey: key)) }

    static func zone(for identifier: String?) -> TimeZone {
        identifier.flatMap(TimeZone.init(identifier:)) ?? .current
    }

    /// The Gregorian calendar in `zone`, for day boundaries.
    static var calendar: Calendar { calendar(in: zone) }

    static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.timeZone = zone
        return calendar
    }

    /// `.dateTime`, but in `zone`.
    static var dateTime: Date.FormatStyle { Date.FormatStyle(calendar: calendar, timeZone: zone) }

    /// "New York (EST)" style label for a zone.
    static func label(_ zone: TimeZone, at date: Date = Date()) -> String {
        let city = zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? zone.identifier
        let short = zone.abbreviation(for: date) ?? ""
        return short.isEmpty ? city : "\(city) (\(short))"
    }
}
