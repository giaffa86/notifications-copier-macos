import AppKit
import ApplicationServices
import SwiftUI
import OSLog
import ServiceManagement
import UserNotifications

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

private enum MenuBarIcon {
    static let template: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let bell = NSBezierPath()
            bell.move(to: NSPoint(x: 10.8, y: 7))
            bell.curve(to: NSPoint(x: 3.4, y: 7), controlPoint1: NSPoint(x: 10.3, y: 2), controlPoint2: NSPoint(x: 4.1, y: 2))
            bell.curve(to: NSPoint(x: 1.7, y: 11.6), controlPoint1: NSPoint(x: 3.1, y: 9.2), controlPoint2: NSPoint(x: 2.5, y: 10.7))
            bell.line(to: NSPoint(x: 7.3, y: 11.6))
            bell.move(to: NSPoint(x: 5.3, y: 13.3))
            bell.curve(to: NSPoint(x: 7.3, y: 14), controlPoint1: NSPoint(x: 5.7, y: 14.1), controlPoint2: NSPoint(x: 6.5, y: 14.4))
            bell.lineWidth = 1.45
            bell.lineCapStyle = .round
            bell.lineJoinStyle = .round
            bell.stroke()
            NSBezierPath(ovalIn: NSRect(x: 6.4, y: 1.3, width: 1.5, height: 1.5)).fill()

            let clipboard = NSBezierPath(roundedRect: NSRect(x: 9.4, y: 8.6, width: 6.9, height: 7.6),
                                         xRadius: 1.25, yRadius: 1.25)
            clipboard.lineWidth = 1.45
            clipboard.stroke()
            NSBezierPath(roundedRect: NSRect(x: 11.1, y: 7.3, width: 3.5, height: 2.5),
                         xRadius: 0.8, yRadius: 0.8).fill()
            for x in [10.7, 12.35, 14.0] {
                NSBezierPath(ovalIn: NSRect(x: x, y: 11.9, width: 1.15, height: 1.15)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }()
}

@main
struct CopierApp: App {
    @StateObject private var monitor: Monitor
    @StateObject private var updates = UpdateController()
    @StateObject private var notificationTest = NotificationTest()
    private var languagePreferences = State(wrappedValue: KeywordLanguagePreferences())
    private var selectedLanguageID = State<String?>(wrappedValue: nil)
    private var newLanguageTag = State(wrappedValue: "")

    init() {
        // MenuBarExtra builds its menu on demand; start monitoring at launch.
        let monitor = Monitor()
        _monitor = StateObject(wrappedValue: monitor)
    }

    var body: some Scene {
        MenuBarExtra {
            CopierMenu(monitor: monitor, updates: updates)
        } label: {
            Image(nsImage: MenuBarIcon.template)
                .accessibilityLabel("Notifications Copier")
        }
        .menuBarExtraStyle(.menu)
        Settings {
            DetectionSettings(
                monitor: monitor,
                notificationTest: notificationTest,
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
    private var lastCopy: (code: String, time: Date)?
    private var pendingTest: (title: String, body: String)?

    struct PasteFocus {
        let pid: pid_t
        let element: AXUIElement
    }

    func prepareTest(_ content: UNNotificationContent, automaticPaste: Bool) -> PasteFocus? {
        pendingTest = (content.title, content.body)
        guard automaticPaste, AXIsProcessTrusted(), let target = focusedEditor() else {
            if automaticPaste { log.notice("No eligible test target at the end of the countdown") }
            return nil
        }
        return target
    }

    func finishTest() {
        pendingTest = nil
    }

    private func focusedEditor() -> PasteFocus? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        var focused: CFTypeRef?
        let application = AXUIElementCreateApplication(app.processIdentifier)
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return PasteFocus(pid: app.processIdentifier, element: unsafeDowncast(focused, to: AXUIElement.self))
    }
    private let log = Logger(subsystem: "local.notificationscopier.macos", category: "Monitor")

    private var detector: Detector {
        Detector(keywords: KeywordLanguage.settings(defaults),
                 pinMin: defaults.object(forKey: "pinMin") as? Int ?? 4,
                 pinMax: defaults.object(forKey: "pinMax") as? Int ?? 8,
                 tokenMin: defaults.object(forKey: "tokenMin") as? Int ?? 5,
                 tokenMax: defaults.object(forKey: "tokenMax") as? Int ?? 10)
    }

    private func copy(_ code: String, allowPaste: Bool) -> Bool {
        if let lastCopy, lastCopy.code == code, Date().timeIntervalSince(lastCopy.time) <= 90 {
            return false
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(code, forType: .string) else {
            log.error("Could not write the detected code to the clipboard")
            return false
        }
        lastCopy = (code, Date())
        status = .copied
        if allowPaste && defaults.bool(forKey: "autoPaste") {
            insertInFocusedField(code)
        }
        return true
    }

    func processDeliveredTest(_ content: UNNotificationContent, target: PasteFocus?) {
        guard enabled, let code = detector.code(in: [content.title, content.subtitle, content.body].joined(separator: "\n"))
        else {
            log.notice("Delivered test did not match the enabled dictionaries")
            return
        }
        if copy(code, allowPaste: false) {
            log.notice("Delivered test copied to the clipboard")
            if let target, defaults.bool(forKey: "autoPaste") {
                insertInFocusedField(code, testTarget: target)
            }
        }
    }

    init() {
        if let legacy = UserDefaults.standard.string(forKey: "keywords"),
           let italian = KeywordLanguage.all.first,
           UserDefaults.standard.object(forKey: italian.wordsKey) == nil {
            UserDefaults.standard.set(italian.words + ", " + legacy, forKey: italian.wordsKey)
        }
        enabled = UserDefaults.standard.bool(forKey: "enabled")
        if enabled { start() }
    }

    private func insertInFocusedField(_ code: String, testTarget: PasteFocus? = nil) {
        let log = Logger(subsystem: "local.notificationscopier.macos", category: "AutoPaste")
        guard AXIsProcessTrusted() else {
            log.notice("Accessibility permission unavailable")
            return
        }
        guard let current = focusedEditor() else {
            log.notice("Focused accessibility element unavailable")
            return
        }
        if let testTarget,
           testTarget.pid != current.pid || !CFEqual(testTarget.element, current.element) {
            log.notice("Test paste skipped because the destination changed")
            return
        }
        let field = current.element
        var role: CFTypeRef?
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard let role = role as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              (subrole as? String) != kAXSecureTextFieldSubrole,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid
        else {
            log.notice("No supported text field in the foreground")
            return
        }

        func focusAndClipboardMatch() -> Bool {
            guard let focused = focusedEditor() else { return false }
            return focused.pid == current.pid && CFEqual(focused.element, field)
                && NSPasteboard.general.string(forType: .string) == code
        }

        // Diagnostic paste uses the editor's native Paste action, which can
        // succeed even when a write to AXSelectedText reports a false success.
        if testTarget == nil {
            let selectedText = kAXSelectedTextAttribute as CFString
            var writable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(field, selectedText, &writable) == .success,
               writable.boolValue,
               focusAndClipboardMatch(),
               AXUIElementSetAttributeValue(field, selectedText, code as CFString) == .success {
                log.notice("Inserted through the selected text attribute")
                return
            }
        }

        // Native editors can support Paste while exposing selected text as read-only.
        var valueWritable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &valueWritable) == .success,
              valueWritable.boolValue,
              focusAndClipboardMatch(),
              NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
        else {
            log.notice("Paste shortcut unavailable for the focused field")
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(current.pid)
        up.postToPid(current.pid)
        log.notice("Sent Paste shortcut to the foreground editor")
    }

    private func start() {
        task?.cancel()
        status = .checking
        lastCopy = nil
        log.notice("Notification monitor started")
        let started = Date().timeIntervalSinceReferenceDate
        task = Task { [weak self] in
            var latest = started
            var seen: Set<Int64> = []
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
                    let detector = self.detector
                    var candidate: String?
                    var foundCodes: Set<String> = []
                    for entry in entries {
                        if entry.date > latest {
                            latest = entry.date
                            seen.removeAll()
                        }
                        guard seen.insert(entry.id).inserted else { continue }
                        if let pendingTest,
                           entry.text.hasPrefix(pendingTest.title + "\n"),
                           entry.text.hasSuffix("\n" + pendingTest.body) { continue }
                        if let code = detector.code(in: entry.text) {
                            candidate = code
                            foundCodes.insert(code)
                        }
                    }
                    let copied = candidate.map { self.copy($0, allowPaste: foundCodes.count == 1) } ?? false
                    if !copied && (status != .copied || lastCopy.map({ Date().timeIntervalSince($0.time) > 4 }) == true) {
                        status = .watching
                    }
                case .failure(NotificationStore.ReadError.access):
                    if status != .access { log.error("Notification database access unavailable") }
                    status = .access
                case .failure(NotificationStore.ReadError.schema):
                    if status != .schema { log.error("Notification database format unsupported") }
                    status = .schema
                case .failure:
                    if status != .query { log.error("Notification database query failed") }
                    status = .query
                }
            }
        }
    }
}

private struct CopierMenu: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var updates: UpdateController
    @Environment(\.openSettings) private var openSettings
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
        Button(localized("menu.settings")) {
            NSApplication.shared.activate(ignoringOtherApps: true)
            // Let the menu close before asking SwiftUI to make Settings key.
            DispatchQueue.main.async {
                openSettings()
            }
        }
        .keyboardShortcut(",")
        Button(localized(updates.busy ? "update.busy" : "update.check")) { updates.check() }
            .disabled(updates.busy)
        Button(localized("menu.quit")) { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@MainActor
private final class NotificationTest: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    @Published private(set) var busy = false
    @Published private(set) var countdown = 0
    @Published private(set) var message: String?

    func send(keyword: String, pinRange: ClosedRange<Int>, automaticPaste: Bool, monitor: Monitor) {
        guard !busy else { return }
        busy = true
        message = nil
        center.delegate = self
        Task {
            defer {
                busy = false
                countdown = 0
            }
            do {
                guard try await center.requestAuthorization(options: [.alert]) else {
                    message = localized("test.permission")
                    return
                }
                if automaticPaste {
                    for seconds in stride(from: 5, through: 1, by: -1) {
                        countdown = seconds
                        try await Task.sleep(for: .seconds(1))
                    }
                    countdown = 0
                }
                let content = UNMutableNotificationContent()
                content.title = localized("test.title")
                let count = Int.random(in: pinRange)
                let digits = (0..<count).map { _ in String(Int.random(in: 0...9)) }.joined()
                content.body = keyword + ": " + digits
                let target = monitor.prepareTest(content, automaticPaste: automaticPaste)
                defer { monitor.finishTest() }
                let id = UUID().uuidString
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
                // UserNotifications can confirm delivery of our own notification without relying on the private database.
                let deadline = ContinuousClock.now.advanced(by: .seconds(8))
                repeat {
                    if let delivered = await center.deliveredNotifications().first(where: { $0.request.identifier == id }) {
                        monitor.processDeliveredTest(delivered.request.content, target: target)
                        message = localized("test.sent")
                        return
                    }
                    try await Task.sleep(for: .milliseconds(200))
                } while ContinuousClock.now < deadline
                message = localized("test.notDelivered")
            } catch {
                message = localized("test.failed")
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}

private struct DetectionSettings: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var notificationTest: NotificationTest
    private var testKeyword = State(wrappedValue: "")
    @AppStorage("autoPaste") private var autoPaste = false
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

    private var testKeywords: [String] {
        let id = languageSelection.wrappedValue
        return languagePreferences.savedKeywords(for: id)
    }

    private var testSelection: Binding<String> {
        Binding(get: {
            testKeywords.contains(testKeyword.wrappedValue)
                ? testKeyword.wrappedValue : (testKeywords.first ?? "")
        }, set: { testKeyword.wrappedValue = $0 })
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
            Section {
                Toggle(localized("menu.copy"), isOn: $monitor.enabled)
                Toggle(localized("menu.paste"), isOn: $autoPaste)
                LaunchAtLoginSetting()
            }
            Section(localized("settings.length")) {
                Stepper(localized("settings.pinMin", Int64(pinMin)), value: $pinMin, in: 1...pinMax)
                Stepper(localized("settings.pinMax", Int64(pinMax)), value: $pinMax, in: pinMin...20)
                Stepper(localized("settings.tokenMin", Int64(tokenMin)), value: $tokenMin, in: 2...tokenMax)
                Stepper(localized("settings.tokenMax", Int64(tokenMax)), value: $tokenMax, in: tokenMin...32)
            }
            Section(localized("settings.languages")) {
                HStack {
                    TextField(localized("settings.languageCode"), text: $newLanguageTag)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addLanguage)
                    Button(localized("settings.add")) { addLanguage() }
                        .disabled(!languagePreferences.canAdd(languageID))
                }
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
                    Spacer()
                    Button(localized("settings.revertLanguages")) { languagePreferences.revert() }
                    Button(localized("settings.saveLanguages")) {
                        languagePreferences.save()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .disabled(!languagePreferences.hasChanges)
            }
            Section(localized("test.section")) {
                if !testKeywords.isEmpty {
                    Picker(localized("test.keyword"), selection: testSelection) {
                        ForEach(testKeywords, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                }
                HStack(spacing: 10) {
                    Button(localized("test.send")) {
                        notificationTest.send(keyword: testSelection.wrappedValue, pinRange: pinMin...pinMax,
                                              automaticPaste: autoPaste, monitor: monitor)
                    }
                    .disabled(notificationTest.busy || !monitor.enabled || testKeywords.isEmpty)
                    if notificationTest.busy {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(localized("test.sending"))
                        if notificationTest.countdown > 0 {
                            Text(localized("test.countdown", Int64(notificationTest.countdown)))
                                .monospacedDigit()
                        }
                    }
                }
                if !notificationTest.busy, let message = notificationTest.message {
                    Text(message).foregroundStyle(.secondary)
                } else if !notificationTest.busy && (!monitor.enabled || testKeywords.isEmpty) {
                    Text(localized(!monitor.enabled ? "test.enableCopy" : "test.saveDictionary"))
                        .foregroundStyle(.secondary)
                }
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


private struct LaunchAtLoginSetting: View {
    private let service = SMAppService.mainApp
    private var serviceStatus = State(wrappedValue: SMAppService.mainApp.status)
    private var failed = State(wrappedValue: false)

    private func refresh() {
        serviceStatus.wrappedValue = service.status
    }

    private func setEnabled(_ enabled: Bool) {
        failed.wrappedValue = false
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch {
            failed.wrappedValue = service.status != .requiresApproval
        }
        refresh()
    }

    var body: some View {
        Toggle(localized("login.toggle"), isOn: Binding(
            get: { serviceStatus.wrappedValue == .enabled },
            set: setEnabled
        ))
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        if serviceStatus.wrappedValue == .requiresApproval || failed.wrappedValue {
            Text(localized(serviceStatus.wrappedValue == .requiresApproval ? "login.approval" : "login.failure"))
                .foregroundStyle(.secondary)
            Button(localized("login.settings")) { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}
