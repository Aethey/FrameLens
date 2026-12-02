import Foundation
import Observation
import SwiftUI

nonisolated enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: L10n.settingsLanguageSystem
        case .simplifiedChinese: L10n.settingsLanguageChinese
        case .english: L10n.settingsLanguageEnglish
        case .japanese: L10n.settingsLanguageJapanese
        }
    }

    var locale: Locale? { self == .system ? nil : Locale(identifier: rawValue) }

    var bundle: Bundle { Self.localizedBundles[self] ?? .main }

    private static let localizedBundles: [AppLanguage: Bundle] = Dictionary(uniqueKeysWithValues:
        AppLanguage.allCases.compactMap { language in
            guard language != .system,
                  let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
                  let bundle = Bundle(url: url) else { return nil }
            return (language, bundle)
        }
    )
}

nonisolated final class AppLocalization: Observable, Sendable {
    static let shared = AppLocalization()

    private let registrar = ObservationRegistrar()
    private static let preferenceKey = "interfaceLanguage"

    private init() {}

    var language: AppLanguage {
        registrar.access(self, keyPath: \.language)
        let stored = UserDefaults.standard.string(forKey: Self.preferenceKey)
        return stored.flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    @MainActor
    func select(_ language: AppLanguage) {
        registrar.withMutation(of: self, keyPath: \.language) {
            if language == .system {
                UserDefaults.standard.removeObject(forKey: Self.preferenceKey)
            } else {
                UserDefaults.standard.set(language.rawValue, forKey: Self.preferenceKey)
            }
        }
    }

    func text(_ key: String) -> String {
        language.bundle.localizedString(forKey: key, value: nil, table: "Localizable")
    }
}

private struct AppLocaleModifier: ViewModifier {
    @Environment(\.locale) private var systemLocale

    func body(content: Content) -> some View {
        content.environment(\.locale, AppLocalization.shared.language.locale ?? systemLocale)
    }
}

extension View {
    func frameLensLocale() -> some View { modifier(AppLocaleModifier()) }
}
