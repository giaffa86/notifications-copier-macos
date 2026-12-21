import Foundation

struct KeywordLanguagePreferences {
    struct Entry: Identifiable, Equatable {
        let language: KeywordLanguage
        var enabled: Bool
        var words: String
        var removed: Bool

        var id: String { language.id }
    }

    var entries: [Entry]
    private var savedEntries: [Entry]

    init(defaults: UserDefaults = .standard) {
        let custom = defaults.string(forKey: KeywordLanguage.customKey) ?? ""
        let removed = Set((defaults.string(forKey: KeywordLanguage.removedKey) ?? "")
            .split(separator: ",").map(String.init))
        let entries = KeywordLanguage.languages(custom: custom).map { language in
            Entry(
                language: language,
                enabled: defaults.object(forKey: language.enabledKey) as? Bool ?? language.enabledByDefault,
                words: defaults.string(forKey: language.wordsKey) ?? language.words,
                removed: removed.contains(language.id)
            )
        }
        self.entries = entries
        self.savedEntries = entries
    }

    var hasChanges: Bool { entries != savedEntries }

    var visibleEntries: [Entry] { entries.filter { !$0.removed } }

    func savedKeywords(for id: String) -> [String] {
        guard let entry = savedEntries.first(where: { $0.id == id && $0.enabled && !$0.removed }) else {
            return []
        }
        var seen = Set<String>()
        return entry.words.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    func selection(requested: String?, preferred: String?) -> String? {
        let visible = visibleEntries
        return visible.first { $0.id == requested }?.id
            ?? visible.first { $0.id == preferred }?.id
            ?? visible.first?.id
    }

    func canAdd(_ id: String) -> Bool {
        id.range(of: #"^[a-z]{2,3}(?:-[a-z0-9]{2,8})*$"#, options: .regularExpression) != nil
            && !visibleEntries.contains { $0.id == id }
    }

    mutating func add(_ id: String) {
        guard canAdd(id) else { return }
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].removed = false
        } else {
            let name = Locale.current.localizedString(forIdentifier: id) ?? id
            let language = KeywordLanguage(id: id, name: name, words: "")
            entries.append(Entry(language: language, enabled: true, words: "", removed: false))
        }
    }

    mutating func revert() {
        entries = savedEntries
    }

    mutating func save(to defaults: UserDefaults = .standard) {
        for entry in entries {
            let saved = savedEntries.first { $0.id == entry.id }
            if entry.enabled != (saved?.enabled ?? entry.language.enabledByDefault) {
                defaults.set(entry.enabled, forKey: entry.language.enabledKey)
            }
            if entry.words != (saved?.words ?? entry.language.words) {
                defaults.set(entry.words, forKey: entry.language.wordsKey)
            }
        }
        if entries.map(\.id) != savedEntries.map(\.id) {
            let builtIn = Set(KeywordLanguage.all.map(\.id))
            let custom = entries.filter { !builtIn.contains($0.id) }.map(\.id)
            defaults.set(custom.joined(separator: ","), forKey: KeywordLanguage.customKey)
        }
        let removed = entries.filter(\.removed).map(\.id)
        let previouslyRemoved = savedEntries.filter(\.removed).map(\.id)
        if removed != previouslyRemoved {
            defaults.set(removed.joined(separator: ","), forKey: KeywordLanguage.removedKey)
        }
        savedEntries = entries
    }
}
