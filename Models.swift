import Foundation

enum TaskPriority: String, CaseIterable, Identifiable {
    case high
    case medium
    case low

    var id: String { rawValue }
}

enum TaskStatus: String, CaseIterable, Identifiable {
    case pending
    case completed

    var id: String { rawValue }
}

struct TaskItem: Identifiable {
    let id: Int64
    var title: String
    var detail: String
    var priority: TaskPriority
    var status: TaskStatus
    var dueDate: Date?
    var category: String
    var createdAt: Date
    var completedAt: Date?
}

struct BillItem: Identifiable {
    let id: Int64
    var name: String
    var amount: Double
    var dueDate: Date
    var frequency: String
    var category: String
    var isPaid: Bool
    var paidDate: Date?
    var notes: String
    var createdAt: Date
}

struct ReminderItem: Identifiable {
    let id: Int64
    var title: String
    var reminderDate: Date
    var isAcknowledged: Bool
    var relatedType: String
    var relatedID: Int64?
    var createdAt: Date
}

struct ChatMessage: Identifiable {
    let id: Int64
    var role: String
    var message: String
    var createdAt: Date
}

struct MemoryRecord: Identifiable {
    let id: Int64
    var key: String
    var value: String
    var source: String
    var createdAt: Date
    var updatedAt: Date
}

enum BotMood: String, CaseIterable {
    case chill, energetic, witty, focused, playful, sarcastic, supportive

    var emoji: String {
        switch self {
        case .chill: return "😎"
        case .energetic: return "⚡"
        case .witty: return "😏"
        case .focused: return "🎯"
        case .playful: return "🎲"
        case .sarcastic: return "🙄"
        case .supportive: return "💪"
        }
    }
}

struct ConversationContext {
    var recentTopics: [String] = []
    var lastUserMood: String = "neutral"
    var consecutiveMessages: Int = 0
    var sessionStarted: Date = Date()
    var lastInteraction: Date = Date()

    var isLongSession: Bool {
        Date().timeIntervalSince(sessionStarted) > 600
    }

    var idleSeconds: TimeInterval {
        Date().timeIntervalSince(lastInteraction)
    }

    mutating func recordTopic(_ topic: String) {
        recentTopics.append(topic)
        if recentTopics.count > 10 { recentTopics.removeFirst() }
        lastInteraction = Date()
        consecutiveMessages += 1
    }

    mutating func reset() {
        recentTopics.removeAll()
        consecutiveMessages = 0
        sessionStarted = Date()
        lastInteraction = Date()
    }
}

enum DateCodec {
    static let iso = ISO8601DateFormatter()

    static func fromString(_ value: String?) -> Date? {
        guard let value else { return nil }
        return iso.date(from: value)
    }

    static func toString(_ date: Date?) -> String? {
        guard let date else { return nil }
        return iso.string(from: date)
    }

    static func displayDate(_ date: Date?) -> String {
        guard let date else { return "N/A" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func shortDate(_ date: Date?) -> String {
        guard let date else { return "N/A" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    static func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static var greetingTime: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "morning"
        case 12..<17: return "afternoon"
        case 17..<21: return "evening"
        default: return "night"
        }
    }

    static func parseNaturalDate(_ text: String) -> Date? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let cal = Calendar.current
        let now = Date()

        if lower == "today" { return now }
        if lower == "tomorrow" { return cal.date(byAdding: .day, value: 1, to: now) }
        if lower == "yesterday" { return cal.date(byAdding: .day, value: -1, to: now) }
        if lower == "next week" { return cal.date(byAdding: .weekOfYear, value: 1, to: now) }
        if lower == "next month" { return cal.date(byAdding: .month, value: 1, to: now) }
        if lower == "end of week" || lower == "eow" {
            let weekday = cal.component(.weekday, from: now)
            let daysToFri = (6 - weekday + 7) % 7
            return cal.date(byAdding: .day, value: max(daysToFri, 1), to: now)
        }
        if lower == "end of month" || lower == "eom" {
            guard let range = cal.range(of: .day, in: .month, for: now) else { return nil }
            let daysLeft = range.count - cal.component(.day, from: now)
            return cal.date(byAdding: .day, value: daysLeft, to: now)
        }

        let weekdays = ["sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7]
        for (name, target) in weekdays {
            if lower == name || lower == "next \(name)" {
                let current = cal.component(.weekday, from: now)
                var diff = target - current
                if diff <= 0 { diff += 7 }
                return cal.date(byAdding: .day, value: diff, to: now)
            }
        }

        let inPattern = try? NSRegularExpression(pattern: #"in\s+(\d+)\s+(minute|hour|day|week|month)s?"#)
        if let m = inPattern?.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           m.numberOfRanges > 2,
           let r1 = Range(m.range(at: 1), in: lower),
           let r2 = Range(m.range(at: 2), in: lower),
           let count = Int(lower[r1]) {
            let unit = String(lower[r2])
            switch unit {
            case "minute": return cal.date(byAdding: .minute, value: count, to: now)
            case "hour": return cal.date(byAdding: .hour, value: count, to: now)
            case "day": return cal.date(byAdding: .day, value: count, to: now)
            case "week": return cal.date(byAdding: .weekOfYear, value: count, to: now)
            case "month": return cal.date(byAdding: .month, value: count, to: now)
            default: break
            }
        }

        let timePattern = try? NSRegularExpression(pattern: #"(?:at|@)\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm)?"#, options: .caseInsensitive)
        if let m = timePattern?.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           m.numberOfRanges > 1,
           let r1 = Range(m.range(at: 1), in: lower),
           var hour = Int(lower[r1]) {
            var minute = 0
            if m.numberOfRanges > 2, let r2 = Range(m.range(at: 2), in: lower) {
                minute = Int(lower[r2]) ?? 0
            }
            if m.numberOfRanges > 3, let r3 = Range(m.range(at: 3), in: lower) {
                let ampm = String(lower[r3]).lowercased()
                if ampm == "pm" && hour < 12 { hour += 12 }
                if ampm == "am" && hour == 12 { hour = 0 }
            }
            var components = cal.dateComponents([.year, .month, .day], from: now)
            components.hour = hour
            components.minute = minute
            if let result = cal.date(from: components), result > now {
                return result
            }
            components.day = (components.day ?? 0) + 1
            return cal.date(from: components)
        }

        return nil
    }
}
