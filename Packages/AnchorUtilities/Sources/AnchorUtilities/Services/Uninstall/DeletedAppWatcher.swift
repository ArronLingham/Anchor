import AppKit
import Combine
import Foundation

/// Notices newly trashed bundles with file-system events. It never scans app
/// leftovers until Review is pressed and never removes anything automatically.
final class DeletedAppWatcher: ObservableObject {
    static let shared = DeletedAppWatcher(
        trash: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"),
        isAvailable: { AppFeature.uninstaller.isAvailable },
        observe: { queue, trash, changed in
            let watcher = AgentLogWatcher(queue: queue) { _, _ in changed() }
            guard watcher.start([trash.path]) else { return nil }
            return { watcher.stop() }
        },
        notify: {
            Notifier.post(title: "App moved to Trash", body: "Open Anchor’s Uninstaller to review its caches, preferences, logs and leftovers.")
        },
        select: { AppUninstaller.shared.select(appURL: $0) }
    )

    struct Candidate: Identifiable {
        var id: String { url.path }
        let url: URL
        let name: String
        let bundleID: String
        fileprivate let session: UninstallerSupport.ScanCancellation
    }

    typealias Observe = (DispatchQueue, URL, @escaping () -> Void) -> (() -> Void)?

    @Published private(set) var candidates: [Candidate] = []
    private let queue: DispatchQueue
    private let trash: URL
    private let isAvailable: () -> Bool
    private let observe: Observe
    private let notify: () -> Void
    private let select: (URL) -> Bool
    private var stopObserving: (() -> Void)? // queue-confined
    private var known = Set<String>() // queue-confined
    private var session: UninstallerSupport.ScanCancellation? // main only

    init(trash: URL, isAvailable: @escaping () -> Bool, observe: @escaping Observe,
         notify: @escaping () -> Void, select: @escaping (URL) -> Bool,
         queue: DispatchQueue = DispatchQueue(label: "com.anchor.deleted-apps", qos: .utility)) {
        self.trash = trash
        self.isAvailable = isAvailable
        self.observe = observe
        self.notify = notify
        self.select = select
        self.queue = queue
    }

    func sync() {
        if isAvailable() {
            guard session == nil else { return }
            let session = UninstallerSupport.ScanCancellation()
            self.session = session
            queue.async { [self] in
                guard accepts(session) else { return }
                let paths = Set(bundleURLs().map(\.path))
                guard accepts(session) else { return }
                known = paths
                stopObserving = observe(queue, trash) { [weak self] in
                    self?.changed(in: session)
                }
            }
        } else if let session {
            session.cancel()
            self.session = nil
            candidates = []
            queue.async { [self] in
                stopObserving?()
                stopObserving = nil
                known.removeAll()
            }
        }
    }

    private func accepts(_ session: UninstallerSupport.ScanCancellation) -> Bool {
        isAvailable() && !session.isCancelled
    }

    private func bundleURLs() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "app" }
    }
    private func changed(in session: UninstallerSupport.ScanCancellation) {
        guard accepts(session) else { return }
        let urls = bundleURLs()
        guard accepts(session) else { return }
        let paths = Set(urls.map(\.path))
        let new = urls.filter { !known.contains($0.path) }
        known = paths
        let found = new.compactMap { url -> Candidate? in
            guard accepts(session), let selection = UninstallerSupport.selection(for: url) else { return nil }
            return Candidate(url: url, name: url.deletingPathExtension().lastPathComponent,
                             bundleID: selection.bundleID, session: session)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.accepts(session) else { return }
            let retained = self.candidates.filter { paths.contains($0.id) }
            let appended = found.filter { item in !retained.contains { $0.id == item.id } }
            self.candidates = Array((retained + appended).suffix(10))
            if !found.isEmpty, self.accepts(session) { self.notify() }
        }
    }
    func review(_ candidate: Candidate) {
        guard accepts(candidate.session),
              candidates.contains(where: { $0.id == candidate.id && $0.session === candidate.session }) else { return }
        // A restored/reinstalled app may now own these files. Refuse a stale
        // deletion suggestion; normal explicit uninstall remains available.
        let installed = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: candidate.bundleID)
        guard !installed.contains(where: { !$0.path.hasPrefix(trash.path + "/") && FileManager.default.fileExists(atPath: $0.path) }) else {
            candidates.removeAll { $0.id == candidate.id }; return
        }
        guard candidate.url.deletingLastPathComponent().standardizedFileURL == trash.standardizedFileURL else { return }
        if accepts(candidate.session), select(candidate.url) {
            candidates.removeAll { $0.id == candidate.id }
        }
    }
}
