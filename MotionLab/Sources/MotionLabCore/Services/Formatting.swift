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
