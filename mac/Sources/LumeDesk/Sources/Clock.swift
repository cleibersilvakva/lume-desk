import Foundation

public enum Clock {
    private static let dias = ["seg", "ter", "qua", "qui", "sex", "sáb", "dom"]
    private static let diasCap = ["Seg", "Ter", "Qua", "Qui", "Sex", "Sáb", "Dom"]
    private static let meses = ["jan", "fev", "mar", "abr", "mai", "jun", "jul", "ago", "set", "out", "nov", "dez"]

    /// Builds the `T` protocol line in Portuguese for the given date and time zone.
    /// Format: `T\t{HH}:{MM}\t{dia}, {d} {mês}\t{Dia-1} {d-1}|{Dia} {d}|{Dia+1} {d+1}`
    public static func line(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let comps = calendar.dateComponents([.hour, .minute, .day, .month, .weekday], from: date)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let day = comps.day ?? 1
        let month = comps.month ?? 1
        let weekdayIdx = mondayBasedWeekday(comps.weekday ?? 2)

        let timeStr = String(format: "%02d:%02d", hour, minute)
        let dateStr = "\(dias[weekdayIdx]), \(day) \(meses[max(0, min(11, month - 1))])"

        let dayParts = [-1, 0, 1].map { offset -> String in
            let shifted = calendar.date(byAdding: .day, value: offset, to: date) ?? date
            let c = calendar.dateComponents([.day, .weekday], from: shifted)
            let wIdx = mondayBasedWeekday(c.weekday ?? 2)
            let d = c.day ?? 1
            return "\(diasCap[wIdx]) \(d)"
        }

        return "T\t\(timeStr)\t\(dateStr)\t\(dayParts.joined(separator: "|"))"
    }

    public static func hhmm(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    /// Converts Foundation weekday (1 = Sunday ... 7 = Saturday) to Monday = 0 ... Sunday = 6.
    private static func mondayBasedWeekday(_ weekday: Int) -> Int {
        (weekday + 5) % 7
    }
}
