import Foundation

/// Lenient text forms used by the settings window: "08:00-12:00，13:00–17:00" and "10:00、15:00".
public enum PlanText {
    static let listSeparators = CharacterSet(charactersIn: ",，、;；\n").union(.whitespaces)
    static let rangeDashes = ["–", "—", "~", "～", "到", "至"]

    public static func parseBlocks(_ text: String) -> (blocks: [FocusBlock], invalid: [String]) {
        var blocks: [FocusBlock] = []
        var invalid: [String] = []
        for token in tokens(text) {
            var t = token
            for d in rangeDashes { t = t.replacingOccurrences(of: d, with: "-") }
            if let b = FocusBlock(parsing: t) { blocks.append(b) } else { invalid.append(token) }
        }
        return (blocks.sorted { $0.start < $1.start }, invalid)
    }

    public static func parseTimes(_ text: String) -> (times: [LocalTime], invalid: [String]) {
        var times: [LocalTime] = []
        var invalid: [String] = []
        for token in tokens(text) {
            let t = token.replacingOccurrences(of: "：", with: ":")
            if let lt = LocalTime(parsing: t), lt.minuteOfDay < 1440 { times.append(lt) } else { invalid.append(token) }
        }
        return (times.sorted(), invalid)
    }

    public static func format(_ blocks: [FocusBlock]) -> String { blocks.map(\.description).joined(separator: ", ") }
    public static func format(_ times: [LocalTime]) -> String { times.map(\.description).joined(separator: ", ") }

    static func tokens(_ text: String) -> [String] {
        // Allow spaces around dashes ("08:00 - 12:00") before splitting on whitespace.
        var t = text.replacingOccurrences(of: "：", with: ":")
        for d in ["-"] + rangeDashes { t = t.replacingOccurrences(of: " \(d) ", with: d).replacingOccurrences(of: " \(d)", with: d).replacingOccurrences(of: "\(d) ", with: d) }
        return t.components(separatedBy: listSeparators).filter { !$0.isEmpty }
    }
}
