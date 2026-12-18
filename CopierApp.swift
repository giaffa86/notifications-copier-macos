import AppKit
import ApplicationServices
import SwiftUI
import OSLog

@main
struct CopierApp: App {
    @StateObject private var monitor = Monitor()

    var body: some Scene {
        MenuBarExtra("Notifications Copier", systemImage: "doc.on.clipboard") {
            Panel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class Monitor: ObservableObject {
    enum Status {
        case paused, checking, watching, copied, access, schema, query

        var message: String {
            switch self {
            case .paused: "Copia automatica in pausa"
            case .checking: "Verifica dell’accesso alle notifiche…"
            case .watching: "In ascolto di nuove notifiche"
            case .copied: "Codice copiato negli appunti"
            case .access: "Accesso al Centro Notifiche non disponibile"
            case .schema: "Formato del Centro Notifiche non supportato"
            case .query: "Lettura temporaneamente non disponibile"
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

struct Panel: View {
    @ObservedObject var monitor: Monitor
    @AppStorage(KeywordLanguage.customKey) private var customLanguages = ""
    private var newLanguageState = State<String>(wrappedValue: "")
    private var newLanguage: String {
        get { newLanguageState.wrappedValue }
        nonmutating set { newLanguageState.wrappedValue = newValue }
    }
    @AppStorage("autoPaste") private var autoPaste = false
    @AppStorage("pinMin") private var pinMin = 4
    @AppStorage("pinMax") private var pinMax = 8
    @AppStorage("tokenMin") private var tokenMin = 5
    @AppStorage("tokenMax") private var tokenMax = 10

    private func addLanguage() {
        let id = newLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "_", with: "-")
        guard id.range(of: #"^[a-z]{2,3}(?:-[a-z0-9]{2,8})*$"#, options: .regularExpression) != nil,
              !KeywordLanguage.languages(custom: customLanguages).contains(where: { $0.id == id })
        else { return }
        customLanguages = [customLanguages, id].filter { !$0.isEmpty }.joined(separator: ",")
        UserDefaults.standard.set(true, forKey: "keywords.enabled." + id)
        newLanguage = ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 10) {
                Toggle("Copia automaticamente", isOn: $monitor.enabled)
                Toggle("Incolla nel campo di testo attivo", isOn: $autoPaste)
            }
            .toggleStyle(.switch)
            .frame(maxWidth: .infinity)

            if monitor.status == .access {
                Button("Apri Accesso completo al disco") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            if autoPaste && !AXIsProcessTrusted() {
                Button("Apri impostazioni Accessibilità") {
                    let key = "AXTrustedCheckOptionPrompt"
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                }
            }

            Divider()
            DisclosureGroup("Impostazioni di rilevamento") {
                VStack(alignment: .leading, spacing: 10) {
                    DisclosureGroup("Parole chiave per lingua") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(KeywordLanguage.languages(custom: customLanguages), id: \.id) {
                                    LanguageSettings(language: $0)
                                }
                                HStack {
                                    TextField("Codice lingua, es. pl", text: newLanguageState.projectedValue)
                                    Button("Aggiungi") { addLanguage() }
                                        .disabled(newLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .frame(height: 180)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        GridRow {
                            Color.clear.frame(width: 0, height: 0)
                            Text("Minimo").foregroundStyle(.secondary)
                            Text("Massimo").foregroundStyle(.secondary)
                        }
                        GridRow {
                            Text("Cifre PIN")
                            limitStepper("Minimo cifre PIN", value: $pinMin, in: 1...pinMax)
                            limitStepper("Massimo cifre PIN", value: $pinMax, in: pinMin...20)
                        }
                        GridRow {
                            Text("Caratteri token")
                            limitStepper("Minimo caratteri token", value: $tokenMin, in: 2...tokenMax)
                            limitStepper("Massimo caratteri token", value: $tokenMax, in: tokenMin...32)
                        }
                    }
                    .font(.subheadline)
                }
                .padding(.top, 8)
            }

            Divider()
            HStack(spacing: 8) {
                Text(monitor.status.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer(minLength: 4)
                Button("Esci") { NSApplication.shared.terminate(nil) }
                    .controlSize(.small)
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 330)
    }

    private func limitStepper(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>) -> some View {
        HStack(spacing: 5) {
            Text(value.wrappedValue.formatted())
                .monospacedDigit()
                .accessibilityHidden(true)
            Stepper(title, value: value, in: range)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityValue(value.wrappedValue.formatted())
        }
    }
}


private struct LanguageSettings: View {
    let language: KeywordLanguage
    @AppStorage private var enabled: Bool
    @AppStorage private var words: String

    init(language: KeywordLanguage) {
        self.language = language
        _enabled = AppStorage(wrappedValue: language.enabledByDefault, language.enabledKey)
        _words = AppStorage(wrappedValue: language.words, language.wordsKey)
    }

    var body: some View {
        Toggle(language.name, isOn: $enabled)
        if enabled {
            TextField("Parole e frasi separate da virgole", text: $words, axis: .vertical)
                .lineLimit(2...4)
        }
    }
}
