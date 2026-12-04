import Foundation

/// The Modified column text: `yyyy-MM-dd HH:mm`, 24-hour, in the given time zone (FR-013).
public enum DateText {
    public static func string(_ date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return "" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let year = c.year, let month = c.month, let day = c.day,
              let hour = c.hour, let minute = c.minute else { return "" }
        return "\(pad(year, 4))-\(pad(month))-\(pad(day)) \(pad(hour)):\(pad(minute))"
    }

    /// 030: a date known only to the day (older server items) shows without a time.
    public static func string(_ date: Date?, precision: DatePrecision, timeZone: TimeZone = .current) -> String {
        let full = string(date, timeZone: timeZone)
        guard precision == .day, let space = full.firstIndex(of: " ") else { return full }
        return String(full[..<space])
    }

    private static func pad(_ value: Int, _ width: Int = 2) -> String {
        let digits = String(value)
        return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
    }
}
