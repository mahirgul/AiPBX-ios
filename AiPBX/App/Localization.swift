import Foundation
import SwiftUI

/// App language: English by default, or another supported language the user
/// picks (login screen or Settings). English text is the key; each
/// <code>.lproj/Localizable.strings holds a translation. Changing it rebuilds the screens (AiPBXApp uses the code
/// as the root view's id), no restart needed.
final class AppLanguage: ObservableObject {
    static let shared = AppLanguage()
    static let supported = ["en", "tr", "az", "bg", "cs", "da", "de", "el", "es", "fi", "fr",
                             "hr", "hu", "it", "nb", "nl", "pl", "pt", "ro", "ru", "sr", "sv", "uk", "zh"]
    /// Names in their own language, so they are recognisable whatever is active.
    static let names = [
        "en": "English", "tr": "Türkçe", "az": "Azərbaycan dili", "bg": "Български",
        "cs": "Čeština", "da": "Dansk", "de": "Deutsch", "el": "Ελληνικά", "es": "Español",
        "fi": "Suomi", "fr": "Français", "hr": "Hrvatski", "hu": "Magyar", "it": "Italiano", "nb": "Norsk bokmål",
        "nl": "Nederlands", "pl": "Polski", "pt": "Português", "ro": "Română", "ru": "Русский",
        "sr": "Srpski", "sv": "Svenska", "uk": "Українська", "zh": "中文",
    ]
    private static let storeKey = "app_language"
    private let stateLock = NSLock()
    private var _bundle: Bundle?

    @Published private(set) var code: String

    fileprivate var currentBundle: Bundle? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _bundle
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.storeKey) ?? "en"
        let resolved = Self.supported.contains(saved) ? saved : "en"
        code = resolved
        _bundle = Self.bundle(for: resolved)
    }

    var displayName: String { Self.names[code] ?? code }

    func set(_ newCode: String) {
        guard Self.supported.contains(newCode) else { return }
        let nextBundle = Self.bundle(for: newCode)
        stateLock.lock()
        _bundle = nextBundle
        stateLock.unlock()
        UserDefaults.standard.set(newCode, forKey: Self.storeKey)
        DispatchQueue.main.async {
            if self.code != newCode {
                self.code = newCode
            }
        }
    }

    private static func bundle(for code: String) -> Bundle? {
        guard code != "en", let path = Bundle.main.path(forResource: code, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }
}

/// Localized text for an English key; %@ placeholders are filled from args.
public func L(_ key: String, _ args: CVarArg...) -> String {
    let text = AppLanguage.shared.currentBundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    return args.isEmpty ? text : String(format: text, arguments: args)
}

/// Language menu used on the login screen.
struct LanguageMenu: View {
    @ObservedObject private var language = AppLanguage.shared

    var body: some View {
        Menu {
            ForEach(AppLanguage.supported, id: \.self) { code in
                Button(AppLanguage.names[code] ?? code) { language.set(code) }
            }
        } label: {
            Label(language.displayName, systemImage: "globe")
                .font(.footnote.weight(.semibold))
        }
        .accessibilityLabel(L("Language"))
    }
}
