import FormaCore
import Foundation

public struct ScheduledMinuteStamp: Sendable, Equatable, Hashable {
    public let year: Int
    public let month: Int
    public let day: Int
    public let hour: Int
    public let minute: Int

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
    }
}

public enum SceneScheduleCalculator {
    public static func hasActiveScheduledTrigger(in scenes: [SmartScene]) -> Bool {
        for scene in scenes where scene.isEnabled {
            for trigger in scene.triggers {
                if case let .scheduledTime(hour, minute, weekdays) = trigger,
                   isValid(hour: hour, minute: minute, weekdays: weekdays) {
                    return true
                }
            }
        }
        return false
    }

    public static func hasActiveAppLifecycleTrigger(in scenes: [SmartScene]) -> Bool {
        for scene in scenes where scene.isEnabled {
            for trigger in scene.triggers {
                switch trigger {
                case .appLaunched, .appTerminated:
                    return true
                default:
                    continue
                }
            }
        }
        return false
    }

    public static func minuteStamp(for date: Date, calendar: Calendar) -> ScheduledMinuteStamp? {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = comps.year,
              let month = comps.month,
              let day = comps.day,
              let hour = comps.hour,
              let minute = comps.minute
        else {
            return nil
        }
        return ScheduledMinuteStamp(year: year, month: month, day: day, hour: hour, minute: minute)
    }

    public static func matchesScheduledTrigger(
        hour: Int,
        minute: Int,
        weekdays: Set<SceneWeekday>,
        at date: Date,
        calendar: Calendar
    ) -> Bool {
        guard isValid(hour: hour, minute: minute, weekdays: weekdays) else {
            return false
        }
        let comps = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let currentWeekdayRaw = comps.weekday,
              let currentWeekday = SceneWeekday(rawValue: currentWeekdayRaw),
              let currentHour = comps.hour,
              let currentMinute = comps.minute
        else {
            return false
        }
        return weekdays.contains(currentWeekday) && currentHour == hour && currentMinute == minute
    }

    public static func nextFireDate(
        for scenes: [SmartScene],
        after referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        var earliest: Date?

        for scene in scenes where scene.isEnabled {
            for trigger in scene.triggers {
                guard case let .scheduledTime(hour, minute, weekdays) = trigger,
                      isValid(hour: hour, minute: minute, weekdays: weekdays)
                else {
                    continue
                }

                for weekday in weekdays {
                    var matching = DateComponents()
                    matching.weekday = weekday.rawValue
                    matching.hour = hour
                    matching.minute = minute
                    matching.second = 0

                    guard let candidate = calendar.nextDate(
                        after: referenceDate,
                        matching: matching,
                        matchingPolicy: .nextTime
                    ) else {
                        continue
                    }

                    if let currentEarliest = earliest {
                        if candidate < currentEarliest {
                            earliest = candidate
                        }
                    } else {
                        earliest = candidate
                    }
                }
            }
        }

        return earliest
    }

    public static func isValid(hour: Int, minute: Int, weekdays: Set<SceneWeekday>) -> Bool {
        (0...23).contains(hour) && (0...59).contains(minute) && !weekdays.isEmpty
    }
}
