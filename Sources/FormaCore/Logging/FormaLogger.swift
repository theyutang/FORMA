import os

public enum FormaLogCategory: String, Sendable, CaseIterable {
    case core = "Core"
    case ui = "UI"
    case display = "Display"
    case thermal = "Thermal"
    case audio = "Audio"
    case system = "System"
    case automation = "Automation"
    case app = "App"
}

public enum FormaLogger {
    public static let subsystem = "com.forma.app"

    public static func logger(for category: FormaLogCategory) -> Logger {
        Logger(subsystem: subsystem, category: category.rawValue)
    }

    public static let core = logger(for: .core)
    public static let ui = logger(for: .ui)
    public static let display = logger(for: .display)
    public static let thermal = logger(for: .thermal)
    public static let audio = logger(for: .audio)
    public static let system = logger(for: .system)
    public static let automation = logger(for: .automation)
    public static let app = logger(for: .app)
}
