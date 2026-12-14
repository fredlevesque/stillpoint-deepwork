import Foundation

// Schedule data published by Stillpoint. Only the times of
// Deep Work events cross the app boundary; titles, notes, and Messages do not.
struct DeepWorkSchedule: Codable, Equatable {
    var version = 1
    var events: [Event]

    struct Event: Codable, Equatable {
        let id: String
        let date: String
        let start: String
        let end: String
        let repeatDaily: Bool

        init?(dictionary: [String: Any]) {
            guard let title = dictionary["title"] as? String,
                  Self.matchesTitle(title),
                  let id = dictionary["id"] as? String, !id.isEmpty,
                  let date = dictionary["date"] as? String,
                  let start = dictionary["start"] as? String,
                  let end = dictionary["end"] as? String else { return nil }
            self.id = id
            self.date = date
            self.start = start
            self.end = end
            repeatDaily = dictionary["repeatDaily"] as? Bool ?? false
        }

        private static func matchesTitle(_ title: String) -> Bool {
            let words = title.lowercased().split(whereSeparator: \.isWhitespace)
            guard (2...3).contains(words.count), words[0] == "deep", words[1] == "work" else { return false }
            return words.count == 2 || words[2].allSatisfy { $0.isASCII && $0.isNumber }
        }
    }

    struct Occurrence: Hashable {
        let eventID: String
        let start: Date
    }

    func activeOccurrences(at now: Date, calendar: Calendar = .current) -> Set<Occurrence> {
        guard version == 1 else { return [] }
        let today = calendar.startOfDay(for: now)
        return Set(events.compactMap { event in
            let parts = event.date.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                  let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
                  let eventDay = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  calendar.component(.year, from: eventDay) == year,
                  calendar.component(.month, from: eventDay) == month,
                  calendar.component(.day, from: eventDay) == day,
                  event.repeatDaily ? eventDay <= today : calendar.isDate(eventDay, inSameDayAs: now),
                  let startMinutes = Self.minutes(event.start), let endMinutes = Self.minutes(event.end),
                  endMinutes > startMinutes,
                  let start = calendar.date(bySettingHour: startMinutes / 60, minute: startMinutes % 60,
                                            second: 0, of: today),
                  let end = calendar.date(bySettingHour: endMinutes / 60, minute: endMinutes % 60,
                                          second: 0, of: today),
                  start <= now, now < end else { return nil }
            return Occurrence(eventID: event.id, start: start)
        })
    }

    private static func minutes(_ time: String) -> Int? {
        let parts = time.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.count == 2 }),
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }
}

enum DeepWorkScheduleBridge {
    static let changed = Notification.Name("local.stillpoint.deepWorkScheduleChanged")
    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stillpoint/DeepWorkSchedule.json")
    }

    static func publish(_ dictionaries: [[String: Any]], to url: URL = defaultURL) throws {
        let snapshot = DeepWorkSchedule(events: dictionaries.compactMap(DeepWorkSchedule.Event.init(dictionary:)))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil,
                                                                      deliverImmediately: true)
    }

    static func read(from url: URL = defaultURL) throws -> DeepWorkSchedule {
        try JSONDecoder().decode(DeepWorkSchedule.self, from: Data(contentsOf: url))
    }
}
