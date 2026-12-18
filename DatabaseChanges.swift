import Darwin
import Dispatch
import Foundation

/// Emits a signal after a filesystem change or a periodic recovery check.
final class DatabaseChanges: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.notificationscopier.database-changes")
    private let paths: [String]
    private let continuation: AsyncStream<Void>.Continuation
    private var sources: [String: any DispatchSourceFileSystemObject] = [:]
    private let timer: any DispatchSourceTimer
    let events: AsyncStream<Void>

    init(path: String, fallback: Duration = .seconds(10)) {
        paths = [URL(fileURLWithPath: path).deletingLastPathComponent().path, path, path + "-wal"]
        let stream = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        events = stream.stream
        continuation = stream.continuation
        timer = DispatchSource.makeTimerSource(queue: queue)
        let milliseconds = Int(fallback.components.seconds * 1000
            + fallback.components.attoseconds / 1_000_000_000_000_000)
        timer.schedule(deadline: .now(), repeating: .milliseconds(milliseconds))
        timer.setEventHandler { [weak self] in self?.signal() }
        timer.resume()
    }

    private func signal() {
        for path in paths where sources[path] == nil {
            let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: queue
            )
            source.setCancelHandler { close(descriptor) }
            source.setEventHandler { [weak self, weak source] in
                guard let self, let source else { return }
                if !source.data.intersection([.delete, .rename, .revoke]).isEmpty {
                    sources.removeValue(forKey: path)?.cancel()
                }
                signal()
            }
            sources[path] = source
            source.resume()
        }
        continuation.yield(())
    }

    deinit {
        timer.cancel()
        for source in sources.values { source.cancel() }
        continuation.finish()
    }
}
