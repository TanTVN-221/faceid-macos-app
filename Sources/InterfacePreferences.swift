import AppKit

enum InterfaceLanguage: String {
    case vietnamese = "vi"
    case english = "en"
    static let key = "uiLanguage"
}

func uiText(_ vietnamese: String, _ english: @autoclosure () -> String) -> String {
    UserDefaults.standard.string(forKey: InterfaceLanguage.key) == InterfaceLanguage.english.rawValue
        ? english() : vietnamese
}

enum InterfaceAppearance: String {
    case system, light, dark
    static let key = "uiAppearance"

    @MainActor static func apply() {
        switch UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .system {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
