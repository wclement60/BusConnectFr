import Foundation

/// Logs persistants pour debug du widget (écrits dans l'App Group UserDefaults).
/// Lisibles depuis l'app principale ET le widget extension.
enum WidgetLogger {
    private static let key = "widget_debug_logs"
    private static let maxLines = 80

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: AppGroupConstants.suiteName)
    }

    static func log(_ message: String) {
        let timestamp = Self.formatter.string(from: Date())
        let line = "[\(timestamp)] \(message)"
        var lines = loadLines()
        lines.append(line)
        if lines.count > maxLines {
            lines = Array(lines.suffix(maxLines))
        }
        defaults?.set(lines, forKey: key)
    }

    static func loadLines() -> [String] {
        defaults?.stringArray(forKey: key) ?? []
    }

    static func clear() {
        defaults?.removeObject(forKey: key)
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
