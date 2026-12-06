import Foundation

/// Display helpers shared by the views. Kept in Core so they are unit-tested.
public enum Formatting {
    /// "0:45", "12:03", "1:02:03".
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "45 s", "2 min", "1 h 30 min".
    public static func shortDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) s" }
        if total < 3600 {
            let m = total / 60, s = total % 60
            return s == 0 ? "\(m) min" : "\(m) min \(s) s"
        }
        let h = total / 3600, m = (total % 3600) / 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// The one timestamp format used for every diagnostic event: "14:03:27.512" (24-hour, milliseconds).
    public static func eventTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        let (c, ms) = components(date, timeZone)
        return String(format: "%02d:%02d:%02d.%03d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0, ms)
    }

    /// Full form of `eventTime`: "2026-12-06 14:03:27.512".
    public static func eventDateTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        let (c, ms) = components(date, timeZone)
        return String(format: "%04d-%02d-%02d %02d:%02d:%02d.%03d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0, ms)
    }

    /// "12.3 ms", or "n/a" when there is no value.
    public static func milliseconds(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "n/a" }
        return String(format: value < 10 ? "%.2f ms" : "%.1f ms", value)
    }

    /// "98.5%" for a 0...1 ratio.
    public static func percent(_ ratio: Double?) -> String {
        guard let ratio, ratio.isFinite else { return "n/a" }
        return String(format: "%.1f%%", ratio * 100)
    }

    private static func components(_ date: Date, _ timeZone: TimeZone) -> (DateComponents, Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // Milliseconds are derived from the epoch value so rounding never produces "1000".
        let ms = Int((date.timeIntervalSince1970 * 1000).rounded(.down)) % 1000
        let wholeSecond = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        return (calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: wholeSecond),
                (ms + 1000) % 1000)
    }

    /// "1,234" style grouping, locale independent so tests are stable.
    public static func count(_ value: Int) -> String {
        let digits = String(abs(value))
        var result = ""
        for (index, character) in digits.reversed().enumerated() {
            if index > 0, index % 3 == 0 { result.append(",") }
            result.append(character)
        }
        return (value < 0 ? "-" : "") + String(result.reversed())
    }
}

/// Matches a profile's remembered target against running applications.
public enum TargetMatcher {
    public static func match(_ descriptor: TargetDescriptor?, in candidates: [TargetApplication]) -> TargetApplication? {
        guard let descriptor else { return nil }
        return candidates.first { $0.bundleIdentifier == descriptor.bundleIdentifier }
    }
}

/// Filters for the activity history list.
public enum HistoryFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case completed
    case interrupted

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .completed: "Completed"
        case .interrupted: "Interrupted"
        }
    }

    public func apply(to sessions: [SessionRecord]) -> [SessionRecord] {
        switch self {
        case .all: sessions
        case .completed: sessions.filter { $0.endReason == .completed }
        case .interrupted: sessions.filter { $0.endReason?.isInterruption == true }
        }
    }
}
