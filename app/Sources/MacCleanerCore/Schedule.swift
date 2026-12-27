import Foundation

extension CleanerSettings {
    /// The next time the schedule starts a run after `date`, or nil when no weekday is chosen.
    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        var matches: [DateComponents] = []
        switch frequency {
        case .daily:
            matches = [DateComponents(hour: hour, minute: minute)]
        case .weekly:
            // Settings count weekdays from Sunday = 0; Calendar counts from Sunday = 1.
            matches = weekdays.map { DateComponents(hour: hour, minute: minute, weekday: $0 + 1) }
        case .monthly:
            matches = [DateComponents(day: dayOfMonth, hour: hour, minute: minute)]
        }
        return matches
            .compactMap { calendar.nextDate(after: date, matching: $0, matchingPolicy: .nextTime) }
            .min()
    }

    /// "every Monday, Thursday at 08:30", the same wording as the terminal installer.
    public var scheduleSummary: String {
        let time = String(format: "%02d:%02d", hour, minute)
        switch frequency {
        case .daily: return "every day at \(time)"
        case .weekly:
            let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
            return "every " + weekdays.sorted().map { names[$0] }.joined(separator: ", ") + " at \(time)"
        case .monthly: return "on day \(dayOfMonth) of every month at \(time)"
        }
    }
}
