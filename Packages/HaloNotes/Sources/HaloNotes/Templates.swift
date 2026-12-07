import Foundation

/// Moment-style date formats for templates and the daily note title (design D16):
/// `YYYY YY MMMM MMM MM M DD D dddd ddd HH H hh h mm ss A a`; every other
/// character is kept literally. Digits are ASCII; names come from `locale`.
public enum MomentFormat {
    static let tokens = [
        "YYYY", "YY", "MMMM", "MMM", "MM", "M", "DD", "D", "dddd", "ddd", "HH", "H", "hh", "h", "mm", "ss", "A", "a",
    ]

    public static func format(_ format: String, date: Date, calendar: Calendar, locale: Locale) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second], from: date)
        let symbols = DateFormatter()
        symbols.locale = locale
        symbols.calendar = calendar
        let year = parts.year ?? 0
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        let weekday = (parts.weekday ?? 1) - 1
        let hour = parts.hour ?? 0
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value % 100)" }

        var result = ""
        var rest = Substring(format)
        while !rest.isEmpty {
            guard let token = tokens.first(where: { rest.hasPrefix($0) }) else {
                result.append(rest.removeFirst())
                continue
            }
            rest.removeFirst(token.count)
            switch token {
            case "YYYY": result += String(year)
            case "YY": result += two(abs(year) % 100)
            case "MMMM": result += symbols.monthSymbols[month - 1]
            case "MMM": result += symbols.shortMonthSymbols[month - 1]
            case "MM": result += two(month)
            case "M": result += String(month)
            case "DD": result += two(day)
            case "D": result += String(day)
            case "dddd": result += symbols.weekdaySymbols[weekday]
            case "ddd": result += symbols.shortWeekdaySymbols[weekday]
            case "HH": result += two(hour)
            case "H": result += String(hour)
            case "hh": result += two(hour12)
            case "h": result += String(hour12)
            case "mm": result += two(parts.minute ?? 0)
            case "ss": result += two(parts.second ?? 0)
            case "A": result += hour < 12 ? symbols.amSymbol : symbols.pmSymbol
            default: result += (hour < 12 ? symbols.amSymbol : symbols.pmSymbol).lowercased(with: locale)
            }
        }
        return result
    }
}

/// Template expansion without code (design D16): `{{title}}`, `{{date}}`
/// (`YYYY-MM-DD`), `{{time}}` (`HH:mm`), `{{date:FORMAT}}` and `{{time:FORMAT}}`.
/// Any other `{{...}}` text is kept unchanged.
public enum TemplateExpander {
    public struct Expansion: Sendable, Equatable {
        /// One stretch of the template and the text it became.
        struct Piece: Sendable, Equatable {
            var template: NSRange
            var output: NSRange
            var isVariable: Bool
        }

        public var text: String
        var pieces: [Piece]

        /// Maps a UTF-16 offset in the template to the expansion. A variable's whole
        /// value takes the provenance of the variable's first character, so a taint
        /// run boundary inside a variable moves to the end of its value.
        public func offset(forTemplateOffset offset: Int) -> Int {
            for piece in pieces where offset < piece.template.location + piece.template.length {
                guard offset >= piece.template.location else { break }
                if piece.isVariable {
                    return offset == piece.template.location ? piece.output.location : NSMaxRange(piece.output)
                }
                return piece.output.location + (offset - piece.template.location)
            }
            return (text as NSString).length
        }

        /// A template run (UTF-16, half open) on the expansion; nil when it covers nothing there.
        public func run(start: Int, end: Int) -> (start: Int, end: Int)? {
            let mapped = (offset(forTemplateOffset: start), offset(forTemplateOffset: end))
            return mapped.0 < mapped.1 ? mapped : nil
        }
    }

    public static func expand(_ template: String, title: String, date: Date, calendar: Calendar, locale: Locale)
        -> Expansion
    {
        let source = template as NSString
        var output = ""
        var outputLength = 0
        var pieces: [Expansion.Piece] = []
        func emit(_ text: String, template range: NSRange, variable: Bool) {
            let length = (text as NSString).length
            guard range.length > 0 else { return }
            pieces.append(
                .init(template: range, output: NSRange(location: outputLength, length: length), isVariable: variable))
            output += text
            outputLength += length
        }
        var cursor = 0
        var search = NSRange(location: 0, length: source.length)
        while true {
            let open = source.range(of: "{{", options: .literal, range: search)
            guard open.location != NSNotFound else { break }
            let afterOpen = NSMaxRange(open)
            let close = source.range(
                of: "}}", options: .literal, range: NSRange(location: afterOpen, length: source.length - afterOpen))
            guard close.location != NSNotFound else { break }
            let name = source.substring(with: NSRange(location: afterOpen, length: close.location - afterOpen))
            let whole = NSRange(location: open.location, length: NSMaxRange(close) - open.location)
            if let value = value(of: name, title: title, date: date, calendar: calendar, locale: locale) {
                emit(
                    source.substring(with: NSRange(location: cursor, length: open.location - cursor)),
                    template: NSRange(location: cursor, length: open.location - cursor), variable: false)
                emit(value, template: whole, variable: true)
                cursor = NSMaxRange(whole)
                search = NSRange(location: cursor, length: source.length - cursor)
            } else {
                // Unknown text stays; a later `{{` may still start a variable.
                search = NSRange(location: afterOpen - 1, length: source.length - afterOpen + 1)
            }
        }
        emit(
            source.substring(from: cursor), template: NSRange(location: cursor, length: source.length - cursor),
            variable: false)
        return Expansion(text: output, pieces: pieces)
    }

    static func value(of name: String, title: String, date: Date, calendar: Calendar, locale: Locale) -> String? {
        switch name {
        case "title": return title
        case "date": return MomentFormat.format("YYYY-MM-DD", date: date, calendar: calendar, locale: locale)
        case "time": return MomentFormat.format("HH:mm", date: date, calendar: calendar, locale: locale)
        default:
            for prefix in ["date:", "time:"] where name.hasPrefix(prefix) {
                let format = String(name.dropFirst(prefix.count))
                return MomentFormat.format(format, date: date, calendar: calendar, locale: locale)
            }
            return nil
        }
    }
}
