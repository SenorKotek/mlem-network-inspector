import Foundation

struct Localization: Sendable {
    let code: String
    let bundle: Bundle
    let locale: Locale

    init(_ language: AppLanguage, preferredLanguages: [String] = Locale.preferredLanguages) {
        let first = preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        code = language == .system ? (first == "ru" ? "ru" : "en") : language.rawValue
        bundle = Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
        locale = Locale(identifier: code == "ru" ? "ru_RU" : "en_US")
    }

    func callAsFunction(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: bundle, locale: locale)
    }

    func number(_ number: Double, digits: Int = 1) -> String {
        number.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))
    }

    func count(_ value: Int) -> String { value.formatted(.number.locale(locale)) }

    func services(_ count: Int) -> String {
        String(localized: "services.count \(count)", bundle: bundle, locale: locale)
    }

    func percent(_ value: Double?) -> String {
        value.map { $0.formatted(.percent.precision(.fractionLength(0...1)).locale(locale)) } ?? self("generic.na")
    }

    func ms(_ value: Double?) -> String {
        value.map { "\(number($0)) \(self("unit.ms"))" } ?? self("generic.na")
    }

    func rate(_ value: Double?) -> String {
        value.map { "\(number($0)) \(self("unit.mbps"))" } ?? self("generic.na")
    }

    func seconds(_ value: Double?) -> String {
        value.map { "\(number($0)) \(self("unit.seconds"))" } ?? self("generic.na")
    }

    func bytes(_ value: Int?) -> String {
        guard let value else { return self("generic.na") }
        return value.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    func date(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    func country(_ countryCode: String?) -> String {
        countryCode.map { locale.localizedString(forRegionCode: $0) ?? $0 } ?? self("generic.na")
    }

    func category(_ key: String) -> String {
        ["ai", "social", "media", "games", "dev", "regional"].contains(key) ? self("category." + key) : key
    }

    func failure(_ failure: DiagnosticFailure, diagnosticCode: Bool = true) -> String {
        let description = self("failure." + failure.kind.rawValue)
        return diagnosticCode ? "\(description) (\(failure.domain) \(failure.code))" : description
    }

    func profile(_ profile: Profile) -> String {
        profile.usesDefaultName ? self("profile.system") : profile.name
    }
}
