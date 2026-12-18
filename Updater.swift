import AppKit
import CryptoKit
import Darwin
import Foundation

struct GitHubUpdates {
    static let repository = "giaffa86/notifications-copier-macos"
    static let archiveName = "Notifications-Copier-macOS.zip"

    struct Release: Decodable {
        let tag_name: String
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let digest: String?
            let size: Int
        }
    }

    enum Failure: Error {
        case invalidRelease, invalidArchive, installationFailed, rollbackFailed
    }

    static func latest(after current: String, session: URLSession = .shared) async throws -> Release? {
        let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        let (data, response) = try await session.data(from: endpoint)
        try check(response)
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard let incoming = parseVersion(release.tag_name), let installed = parseVersion(current) else {
            throw Failure.invalidRelease
        }
        return installed.lexicographicallyPrecedes(incoming) ? release : nil
    }

    static func parseVersion(_ value: String) -> [Int]? {
        let parts = value.dropFirst(value.hasPrefix("v") ? 1 : 0).split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.range(of: #"^[0-9]+$"#, options: .regularExpression) == nil ? nil : Int(part)
        }
        return parts.count == 3 && numbers.count == 3 ? numbers : nil
    }

    static func stage(_ release: Release, nextTo installed: URL, identifier: String) async throws -> URL {
        let expected = URL(string: "https://github.com/\(repository)/releases/download/\(release.tag_name)/\(archiveName)")
        guard let asset = release.assets.first(where: { $0.name == archiveName }),
              asset.browser_download_url == expected,
              let digest = asset.digest, digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil,
              (1...50_000_000).contains(asset.size) else { throw Failure.invalidRelease }

        // Staging beside the current bundle lets the filesystem swap them atomically.
        let files = FileManager.default
        let folder = installed.deletingLastPathComponent().appendingPathComponent(".notifications-copier-update-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let (download, response) = try await URLSession.shared.download(from: asset.browser_download_url)
            defer { try? files.removeItem(at: download) }
            try check(response)
            let data = try Data(contentsOf: download, options: .mappedIfSafe)
            guard data.count == asset.size,
                  "sha256:" + SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
            else { throw Failure.invalidArchive }

            try run("/usr/bin/ditto", ["-x", "-k", download.path, folder.path])
            let staged = folder.appendingPathComponent("Notifications Copier.app")
            guard let bundle = Bundle(url: staged),
                  bundle.bundleIdentifier == identifier,
                  let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
                  parseVersion(version) == parseVersion(release.tag_name)
            else { throw Failure.invalidArchive }
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path])
            return staged
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    static func swap(_ first: URL, _ second: URL) throws {
        guard renameatx_np(AT_FDCWD, first.path, AT_FDCWD, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure.installationFailed
        }
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse,
              http.url?.scheme == "https", http.statusCode == 200 else { throw Failure.invalidRelease }
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.invalidArchive }
    }
}

@MainActor
final class UpdateController: ObservableObject {
    @Published private(set) var busy = false

    func check() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let bundle = Bundle.main
                guard let current = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
                      let identifier = bundle.bundleIdentifier else { throw GitHubUpdates.Failure.invalidRelease }
                guard let release = try await GitHubUpdates.latest(after: current) else {
                    alert("update.current")
                    return
                }
                guard confirm(release.tag_name) else { return }
                let installed = bundle.bundleURL
                let staged = try await GitHubUpdates.stage(release, nextTo: installed, identifier: identifier)
                var removeStaging = true
                defer {
                    if removeStaging {
                        try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
                    }
                }

                try GitHubUpdates.swap(installed, staged)
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                configuration.activates = false
                do {
                    _ = try await NSWorkspace.shared.openApplication(at: installed, configuration: configuration)
                } catch {
                    do { try GitHubUpdates.swap(installed, staged) }
                    catch {
                        removeStaging = false
                        alert("update.rollback", detail: staged.path)
                        return
                    }
                    throw error
                }
                try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
                NSApplication.shared.terminate(nil)
            } catch {
                alert("update.failed", detail: localized("update.failedDetail"))
            }
        }
    }

    private func confirm(_ version: String) -> Bool {
        let dialog = NSAlert()
        dialog.messageText = localized("update.available", version)
        dialog.informativeText = localized("update.confirm")
        dialog.addButton(withTitle: localized("update.install"))
        dialog.addButton(withTitle: localized("update.cancel"))
        NSApplication.shared.activate(ignoringOtherApps: true)
        return dialog.runModal() == .alertFirstButtonReturn
    }

    private func alert(_ key: String, detail: String? = nil) {
        let dialog = NSAlert()
        dialog.messageText = localized(key)
        dialog.informativeText = detail ?? ""
        dialog.addButton(withTitle: localized("update.ok"))
        NSApplication.shared.activate(ignoringOtherApps: true)
        dialog.runModal()
    }
}
