import Foundation

struct City: Identifiable {
    let name: String
    let zone: TimeZone
    var id: String { zone.identifier }

    static let all = [
        City("San Francisco", "America/Los_Angeles"),
        City("New York", "America/New_York"),
        City("London", "Europe/London"),
        City("Singapore", "Asia/Singapore"),
        City("Tokyo", "Asia/Tokyo"),
        City("Sydney", "Australia/Sydney")
    ].compactMap { $0 }

    init?(_ name: String, _ identifier: String) {
        guard let zone = TimeZone(identifier: identifier) else {
            return nil
        }
        self.name = name
        self.zone = zone
    }

    func hour(at date: Date) -> Int {
        calendar.component(.hour, from: date)
    }

    func workingHours(on date: Date) -> Range<Int> {
        calendar.isDateInWeekend(date) ? 0..<0 : 9..<17
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}
