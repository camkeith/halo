import Foundation

/// Finds links for the visible notes detail. The router decides which destinations can be opened.
public enum CalendarNoteLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    public static func find(in notes: String) -> [URL] {
        guard let detector else { return [] }
        let range = NSRange(notes.startIndex..<notes.endIndex, in: notes)
        var seen = Set<URL>()
        return detector.matches(in: notes, range: range).compactMap(\.url).filter { seen.insert($0).inserted }
    }
}
