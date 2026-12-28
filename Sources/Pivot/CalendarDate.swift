// SPDX-License-Identifier: Apache-2.0
import JSON

/// A day of the proleptic Gregorian calendar, read from `YYYY-MM-DD` with or without a time.
package struct CalendarDate {
    let year: Int, month: Int, day: Int
    /// As written; nil without a time.
    let hour: Int?

    package init?(_ text: String) {
        let bytes = Array(text.utf8)
        guard bytes.count == 10 || (bytes.count > 11 && [UInt8(ascii: "T"), UInt8(ascii: "t"), UInt8(ascii: " ")].contains(bytes[10])),
              bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            bytes[range].reduce(0 as Int?) { value, byte in
                guard let value, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
                return value * 10 + Int(byte - UInt8(ascii: "0"))
            }
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              year > 0, (1...12).contains(month), (1...Self.days(in: month, of: year)).contains(day) else { return nil }
        self.year = year
        self.month = month
        self.day = day
        hour = bytes.count >= 13 && (bytes.count == 13 || bytes[13] == UInt8(ascii: ":")) ? number(11..<13).flatMap { $0 < 24 ? $0 : nil } : nil
    }

    private init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
        hour = nil
    }

    static func isLeap(_ year: Int) -> Bool { year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) }

    static func days(in month: Int, of year: Int) -> Int {
        [31, isLeap(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    /// The period the date lies in; nil for the hour of a date without a time.
    func value(_ part: PivotDefinition.DatePart) -> JSON? {
        switch part {
        case .monthOfYear: .number(JSONNumber(integer: month))
        case .weekday: .number(JSONNumber(integer: Self.weekday(year, dayOfYear)))
        case .hour: hour.map { .number(JSONNumber(integer: $0)) }
        case .dayOfMonth: .number(JSONNumber(integer: day))
        case .dayOfYear: .number(JSONNumber(integer: dayOfYear))
        case .weekOfYear: .number(JSONNumber(integer: isoWeek.week))
        case .year, .quarter, .month, .week, .day: .string(text(part))
        }
    }

    /// Every period from the first to the last of `occurring`, or the whole
    /// cycle for parts that repeat. Nil if there are more than `limit`.
    static func periods(_ part: PivotDefinition.DatePart, covering occurring: [JSON], limit: Int) -> [JSON]? {
        func numbers(_ range: ClosedRange<Int>) -> [JSON] { range.map { .number(JSONNumber(integer: $0)) } }
        switch part {
        case .monthOfYear: return numbers(1...12)
        case .weekday: return numbers(1...7)
        case .hour: return numbers(0...23)
        case .dayOfMonth: return numbers(1...31)
        case .dayOfYear: return numbers(1...366)
        case .weekOfYear: return numbers(1...53)
        case .year, .quarter, .month, .week, .day: break
        }
        // The texts are of equal length and sort by time.
        let texts = occurring.compactMap(\.stringValue)
        guard let first = texts.min(), let last = texts.max(), var date = CalendarDate(startOf: first, part) else { return [] }
        var periods: [JSON] = []
        while true {
            let text = date.text(part)
            periods.append(.string(text))
            if text >= last { return periods }
            guard periods.count < limit else { return nil }
            date = date.next(part)
        }
    }

    /// A day within the period, from its text.
    private init?(startOf text: String, _ part: PivotDefinition.DatePart) {
        let numbers = text.split(separator: "-").compactMap { Int($0.drop { $0 == "Q" || $0 == "W" }) }
        guard let year = numbers.first else { return nil }
        switch part {
        case .year: self.init(year: year, month: 1, day: 1)
        case .quarter: self.init(year: year, month: numbers[1] * 3 - 2, day: 1)
        case .month: self.init(year: year, month: numbers[1], day: 1)
        case .day: self.init(year: year, month: numbers[1], day: numbers[2])
        case .week:
            // January 4 always lies in the first week.
            self = CalendarDate(year: year, month: 1, day: 4).adding(days: (numbers[1] - 1) * 7)
        case .monthOfYear, .weekday, .hour, .dayOfMonth, .dayOfYear, .weekOfYear: return nil
        }
    }

    private func next(_ part: PivotDefinition.DatePart) -> CalendarDate {
        switch part {
        case .year: return adding(months: 12)
        case .quarter: return adding(months: 3)
        case .month: return adding(months: 1)
        case .week: return adding(days: 7)
        case .day, .monthOfYear, .weekday, .hour, .dayOfMonth, .dayOfYear, .weekOfYear: return adding(days: 1)
        }
    }

    /// The first day of a later month.
    private func adding(months: Int) -> CalendarDate {
        let count = month - 1 + months
        return CalendarDate(year: year + count / 12, month: count % 12 + 1, day: 1)
    }

    private func adding(days: Int) -> CalendarDate {
        var (year, month, day) = (year, month, day + days)
        while day > Self.days(in: month, of: year) {
            day -= Self.days(in: month, of: year)
            month += 1
            if month > 12 { (year, month) = (year + 1, 1) }
        }
        return CalendarDate(year: year, month: month, day: day)
    }

    private func text(_ part: PivotDefinition.DatePart) -> String {
        func pad(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        switch part {
        case .year: return pad(year, 4)
        case .quarter: return "\(pad(year, 4))-Q\((month + 2) / 3)"
        case .month: return "\(pad(year, 4))-\(pad(month, 2))"
        case .day: return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
        case .week:
            let (weekYear, week) = isoWeek
            return "\(pad(weekYear, 4))-W\(pad(week, 2))"
        case .monthOfYear, .weekday, .hour, .dayOfMonth, .dayOfYear, .weekOfYear: preconditionFailure("a number, not a text")
        }
    }

    /// The days since the first day of the year 1.
    var dayNumber: Int {
        let previous = year - 1
        return previous * 365 + previous / 4 - previous / 100 + previous / 400 + dayOfYear
    }

    private var dayOfYear: Int { (1..<month).reduce(day) { $0 + Self.days(in: $1, of: year) } }

    private var isoWeek: (year: Int, week: Int) {
        let week = (dayOfYear - Self.weekday(year, dayOfYear) + 10) / 7
        if week < 1 { return (year - 1, Self.weeks(in: year - 1)) }
        if week > Self.weeks(in: year) { return (year + 1, 1) }
        return (year, week)
    }

    /// Monday is 1, Sunday is 7.
    private static func weekday(_ year: Int, _ dayOfYear: Int) -> Int {
        let previous = year - 1
        let days = previous * 365 + previous / 4 - previous / 100 + previous / 400 + dayOfYear
        return (days - 1) % 7 + 1
    }

    private static func weeks(in year: Int) -> Int {
        let first = weekday(year, 1)
        return first == 4 || (first == 3 && isLeap(year)) ? 53 : 52
    }
}
