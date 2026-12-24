import Foundation

// Translation of the UI in the Pippa module (docs/development.md "Localization").
//
// Like `L(_:table:_:)` in PippaCore, but with the Bundle.module of this module.
// Tables: "App", "Views", "Settings", … in Localization/{en,de}.lproj/<Table>.strings (list in scripts/check-strings.py).
// SwiftUI: `Text(T("Open", table: "App"))` – a String, so no second lookup through LocalizedStringKey in Bundle.main.
// Generic type parameters are not named `T` here, otherwise they shadow this function.

/// Translates `key` from the Pippa table `table`; if missing, the English key appears.
func T(_ key: String, table: String, _ args: CVarArg...) -> String {
    let format = Bundle.module.localizedString(forKey: key, value: key, table: table)
    if args.isEmpty { return format }
    return String(format: format, locale: Locale.current, arguments: args)
}

/// `key` in every language Pippa speaks, one after the other: who works in German still types "settings". For search
/// words only, never shown.
func T(_ key: String, table: String, everyLanguage: Bool) -> String {
    guard everyLanguage else { return T(key, table: table) }
    return languages.map { $0.localizedString(forKey: key, value: key, table: table) }.joined(separator: " ")
}

private let languages = Bundle.module.localizations.compactMap { Bundle.module.path(forResource: $0, ofType: "lproj") }.compactMap(Bundle.init(path:))
