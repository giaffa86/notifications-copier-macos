import AppKit
import ApplicationServices
import SwiftUI
import OSLog

func localized(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

func localized(_ key: String, _ argument: CVarArg) -> String {
    String.localizedStringWithFormat(localized(key), argument)
}

private extension KeywordLanguage {
    var displayName: String {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return locale.localizedString(forIdentifier: id) ?? name
    }
}

@main
struct CopierApp: App {
    @StateObject private var monitor = Monitor()
    @StateObject private var updates = UpdateController()
    private var languagePreferences = State(wrappedValue: KeywordLanguagePreferences())
    private var selectedLanguageID = State<String?>(wrappedValue: nil)
    private var newLanguageTag = State(wrappedValue: "")

    var body: some Scene {
        MenuBarExtra("Notifications Copier", systemImage: "doc.on.clipboard") {
            CopierMenu(monitor: monitor, updates: updates)
        }
        .menuBarExtraStyle(.menu)
        Settings {
            DetectionSettings(
                languagePreferences: languagePreferences.projectedValue,
                selectedLanguageID: selectedLanguageID.projectedValue,
                newLanguageTag: newLanguageTag.projectedValue
            )
        }
    }
}

@MainActor
final class Monitor: ObservableObject {
    enum Status {
        case paused, checking, watching, copied, access, schema, query

        var message: String {
            switch self {
            case .paused: localized("status.paused")
            case .checking: localized("status.checking")
            case .watching: localized("status.watching")
            case .copied: localized("status.copied")
            case .access: localized("status.access")
            case .schema: localized("status.schema")
            case .query: localized("status.query")
            }
        }
    }

    @Published private(set) var status = Status.paused
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "enabled")
            if enabled { start() } else {
                task?.cancel()
                status = .paused
            }
        }
    }

    private let defaults = UserDefaults.standard
    private var task: Task<Void, Never>?

    init() {
        if let legacy = UserDefaults.standard.string(forKey: "keywords"),
           let italian = KeywordLanguage.all.first,
           UserDefaults.standard.object(forKey: italian.wordsKey) == nil {
            UserDefaults.standard.set(italian.words + ", " + legacy, forKey: italian.wordsKey)
        }
        enabled = UserDefaults.standard.bool(forKey: "enabled")
        if enabled { start() }
    }

    private func insertInFocusedField(_ code: String) {
        let log = Logger(subsystem: "local.notificationscopier.macos", category: "AutoPaste")
        guard AXIsProcessTrusted() else {
            log.notice("Accessibility permission unavailable")
            return
        }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }

        let application = AXUIElementCreateApplication(frontmost.processIdentifier)
        let focusedAttribute = kAXFocusedUIElementAttribute as CFString
        var focusedValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, focusedAttribute, &focusedValue) == .success,
              let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID()
        else {
            log.notice("Focused accessibility element unavailable")
            return
        }
        let field = unsafeDowncast(focusedValue, to: AXUIElement.self)
        var role: CFTypeRef?
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard let role = role as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              (subrole as? String) != kAXSecureTextFieldSubrole,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost.processIdentifier
        else {
            log.notice("No supported text field in the foreground")
            return
        }

        let selectedText = kAXSelectedTextAttribute as CFString
        var writable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(field, selectedText, &writable) == .success,
           writable.boolValue,
           AXUIElementSetAttributeValue(field, selectedText, code as CFString) == .success {
            log.notice("Inserted through the selected text attribute")
            return
        }
        log.notice("Selected text attribute rejected insertion")

        // Native editors can support Paste while exposing selected text as read-only.
        var valueWritable = DarwinBoolean(false)
        var stillFocused: CFTypeRef?
        guard AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &valueWritable) == .success,
              valueWritable.boolValue,
              AXUIElementCopyAttributeValue(application, focusedAttribute, &stillFocused) == .success,
              let stillFocused, CFEqual(stillFocused, field),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost.processIdentifier,
              NSPasteboard.general.string(forType: .string) == code,
              CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
        else {
            log.notice("Paste shortcut unavailable for the focused field")
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(frontmost.processIdentifier)
        up.postToPid(frontmost.processIdentifier)
        log.notice("Sent Paste shortcut to the foreground editor")
    }

    private func start() {
        task?.cancel()
        status = .checking
        let started = Date().timeIntervalSinceReferenceDate
        task = Task { [weak self] in
            var latest = started
            var seen: Set<Int64> = []
            var lastCopy: (code: String, time: Date)?
            let store = NotificationStore.system
            let changes = DatabaseChanges(path: store.path)
            defer { withExtendedLifetime(changes) {} }
            for await _ in changes.events {
                // Give SQLite a moment to finish the WAL commit after the write signal.
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                let since = latest
                let result = await Task.detached {
                    Result { try store.entries(since: since) }
                }.value
                guard !Task.isCancelled, let self else { return }
                switch result {
                case .success(let entries):
                    let detector = Detector(
                        keywords: KeywordLanguage.settings(defaults),
                        pinMin: defaults.object(forKey: "pinMin") as? Int ?? 4,
                        pinMax: defaults.object(forKey: "pinMax") as? Int ?? 8,
                        tokenMin: defaults.object(forKey: "tokenMin") as? Int ?? 5,
                        tokenMax: defaults.object(forKey: "tokenMax") as? Int ?? 10
                    )
                    var candidate: String?
                    var foundCodes: Set<String> = []
                    for entry in entries {
                        if entry.date > latest {
                            latest = entry.date
                            seen.removeAll()
                        }
                        guard seen.insert(entry.id).inserted else { continue }
                        if let code = detector.code(in: entry.text) {
                            candidate = code
                            foundCodes.insert(code)
                        }
                    }
                    if let candidate,
                       lastCopy?.code != candidate || lastCopy.map({ Date().timeIntervalSince($0.time) > 90 }) == true {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(candidate, forType: .string)
                        lastCopy = (candidate, Date())
                        status = .copied
                        if defaults.bool(forKey: "autoPaste"), foundCodes.count == 1 {
                            insertInFocusedField(candidate)
                        }
                    } else if status != .copied || lastCopy.map({ Date().timeIntervalSince($0.time) > 4 }) == true {
                        status = .watching
                    }
                case .failure(NotificationStore.ReadError.access):
                    status = .access
                case .failure(NotificationStore.ReadError.schema):
                    status = .schema
                case .failure:
                    status = .query
                }
            }
        }
    }
}

private struct CopierMenu: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var updates: UpdateController
    @AppStorage("autoPaste") private var autoPaste = false

    var body: some View {
        Toggle(localized("menu.copy"), isOn: $monitor.enabled)
        Toggle(localized("menu.paste"), isOn: $autoPaste)
        Divider()
        Text(monitor.status.message)
        if monitor.status == .access {
            Button(localized("menu.disk")) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        if autoPaste && !AXIsProcessTrusted() {
            Button(localized("menu.accessibility")) {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        }
        Divider()
        SettingsLink {
            Text(localized("menu.settings"))
        }
        .keyboardShortcut(",")
        Button(localized(updates.busy ? "update.busy" : "update.check")) { updates.check() }
            .disabled(updates.busy)
        Button(localized("menu.quit")) { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

private struct DetectionSettings: View {
    @Binding var languagePreferences: KeywordLanguagePreferences
    @Binding var selectedLanguageID: String?
    @Binding var newLanguageTag: String
    @AppStorage("pinMin") private var pinMin = 4
    @AppStorage("pinMax") private var pinMax = 8
    @AppStorage("tokenMin") private var tokenMin = 5
    @AppStorage("tokenMax") private var tokenMax = 10

    private var languageID: String {
        newLanguageTag.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "_", with: "-")
    }

    private var languageSelection: Binding<String> {
        Binding(
            get: {
                languagePreferences.selection(
                    requested: selectedLanguageID,
                    preferred: Bundle.main.preferredLocalizations.first
                ) ?? ""
            },
            set: { selectedLanguageID = $0 }
        )
    }

    private func addLanguage() {
        let id = languageID
        guard languagePreferences.canAdd(id) else { return }
        languagePreferences.add(id)
        selectedLanguageID = id
        newLanguageTag = ""
    }

    var body: some View {
        Form {
            Section(localized("settings.length")) {
                Stepper(localized("settings.pinMin", Int64(pinMin)), value: $pinMin, in: 1...pinMax)
                Stepper(localized("settings.pinMax", Int64(pinMax)), value: $pinMax, in: pinMin...20)
                Stepper(localized("settings.tokenMin", Int64(tokenMin)), value: $tokenMin, in: 2...tokenMax)
                Stepper(localized("settings.tokenMax", Int64(tokenMax)), value: $tokenMax, in: tokenMin...32)
            }
            Section(localized("settings.languages")) {
                if languagePreferences.visibleEntries.isEmpty {
                    Text(localized("settings.empty"))
                        .foregroundStyle(.secondary)
                } else {
                    Picker(localized("settings.dictionary"), selection: languageSelection) {
                        ForEach(languagePreferences.visibleEntries) { entry in
                            Text(verbatim: "\(entry.language.displayName) (\(entry.id))").tag(entry.id)
                        }
                    }
                    .pickerStyle(.menu)
                    ForEach($languagePreferences.entries) { $entry in
                        if entry.id == languageSelection.wrappedValue {
                            LanguageSettings(entry: $entry)
                        }
                    }
                }
                HStack {
                    TextField(localized("settings.languageCode"), text: $newLanguageTag)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addLanguage)
                    Button(localized("settings.add")) { addLanguage() }
                        .disabled(!languagePreferences.canAdd(languageID))
                }
                HStack {
                    Spacer()
                    Button(localized("settings.revertLanguages")) { languagePreferences.revert() }
                    Button(localized("settings.saveLanguages")) {
                        languagePreferences.save()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .disabled(!languagePreferences.hasChanges)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 510)
    }
}

private struct LanguageSettings: View {
    @Binding var entry: KeywordLanguagePreferences.Entry
    private var languageName: String { entry.language.displayName }

    var body: some View {
        HStack {
            Toggle(localized("language.enable"), isOn: $entry.enabled)
                .accessibilityLabel(localized("language.enableName", languageName))
            Spacer()
            Button(localized("language.remove"), role: .destructive) { entry.removed = true }
                .accessibilityLabel(localized("language.removeName", languageName))
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(localized("language.instructions"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $entry.words)
                .font(.body)
                .padding(5)
                .scrollContentBackground(.hidden)
                .frame(height: 76)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .accessibilityLabel(localized("language.keywordsName", languageName))
        }
    }
}
