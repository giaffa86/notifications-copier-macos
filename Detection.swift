import Foundation

struct KeywordLanguage: Equatable {
    let id: String
    let name: String
    let words: String

    static let all: [Self] = [
        .init(id: "it", name: "Italiano", words: "codice di verifica, codice di accesso, codice di sicurezza, codice di autenticazione, codice di conferma, codice monouso, codice temporaneo, codice, otp, pin, token"),
        .init(id: "en", name: "English", words: "verification code, security code, sign-in code, sign in code, login code, access code, authentication code, confirmation code, one-time code, one-time password, passcode, authcode, auth code, code, otp, pin, token"),
        .init(id: "es", name: "Español", words: "código de verificación, código de acceso, código de seguridad, código de un solo uso, código, otp, pin"),
        .init(id: "fr", name: "Français", words: "code de vérification, code de sécurité, code de connexion, code à usage unique, code, otp, pin"),
        .init(id: "de", name: "Deutsch", words: "Bestätigungscode, Sicherheitscode, Anmeldecode, Einmalcode, Verifizierungscode, Einmalpasswort, Code, otp, pin"),
        .init(id: "pt", name: "Português", words: "código de verificação, código de acesso, código de segurança, código de uso único, código, otp, pin"),
        .init(id: "nl", name: "Nederlands", words: "verificatiecode, beveiligingscode, inlogcode, toegangscode, eenmalige code, code, otp, pin")
    ]

    var enabledByDefault: Bool { !words.isEmpty }
    var enabledKey: String { "keywords.enabled." + id }
    var wordsKey: String { "keywords.words." + id }

    static let customKey = "keywords.customLanguages"
    static let removedKey = "keywords.removedLanguages"

    static func languages(custom: String) -> [Self] {
        all + custom.split(separator: ",").map {
            Self(id: String($0), name: Locale.current.localizedString(forIdentifier: String($0)) ?? String($0), words: "")
        }
    }

    static func visibleLanguages(custom: String, removed: String) -> [Self] {
        let hidden = Set(removed.split(separator: ",").map(String.init))
        return languages(custom: custom).filter { !hidden.contains($0.id) }
    }

    static func settings(_ defaults: UserDefaults) -> String {
        visibleLanguages(custom: defaults.string(forKey: customKey) ?? "",
                         removed: defaults.string(forKey: removedKey) ?? "").filter { defaults.object(forKey: $0.enabledKey) as? Bool ?? $0.enabledByDefault }
            .map { defaults.string(forKey: $0.wordsKey) ?? $0.words }
            .joined(separator: ",")
    }
}

struct Detector {
    let keywords: String
    let pinMin: Int
    let pinMax: Int
    let tokenMin: Int
    let tokenMax: Int

    func code(in text: String) -> String? {
        let terms = keywords.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:))
        guard !terms.isEmpty else { return nil }

        let left = #"(?<![\p{L}\p{N}_])"#
        let right = #"(?![\p{L}\p{N}_])"#
        let keyword = left + "(?:" + terms.joined(separator: "|") + ")" + right
        guard !matches(keyword, in: text).isEmpty else { return nil }

        let pinLength = "\(min(pinMin, pinMax)),\(max(pinMin, pinMax))"
        let tokenLength = "\(min(tokenMin, tokenMax)),\(max(tokenMin, tokenMax))"
        let pin = left + "[0-9]{\(pinLength)}" + right
        let token = left + #"(?=[A-Za-z0-9]*[0-9])(?=[A-Za-z0-9]*[A-Za-z])[A-Za-z0-9]{"# + tokenLength + "}" + right
        let candidate = "(?:" + pin + "|" + token + ")"

        // A phrase followed by a code is stronger evidence than an unrelated
        // number elsewhere in the notification.
        let separator = #"[\s:：=–—-]*"#
        let connector = #"(?:(?:è|is|es|est|ist|è)\b[\s:：=–—-]*)?"#
        let linked = matches(keyword + separator + connector + "[«“\"']?(" + candidate + ")", in: text, group: 1)
        if !linked.isEmpty { return unique(linked) }

        return unique(matches(candidate, in: text))
    }

    private func unique(_ values: [String]) -> String? {
        let distinct = Set(values)
        return distinct.count == 1 ? distinct.first : nil
    }

    private func matches(_ pattern: String, in text: String, group: Int = 0) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: group), in: text).map { String(text[$0]) }
        }
    }
}
