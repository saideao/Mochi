import CoreServices
import Foundation

/// File events are hints. A dropped batch asks the reader to reconcile all paths.
/// Main-queue delivery keeps the UI and pending path set on one thread.
final class Watcher {
    private let changed: ([String]?) -> Void
    private var stream: FSEventStreamRef?

    init(_ folders: [String], changed: @escaping ([String]?) -> Void) {
        self.changed = changed
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, raw, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue()
            let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            guard count <= 256, !(0..<count).contains(where: { flags[$0] & lost != 0 }) else {
                watcher.changed(nil)
                return
            }
            watcher.changed((0..<count).map { String(cString: paths[$0]) })
        }
        stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, folders as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.06,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// A writer may keep a file open for hours, delaying FSEvents until close.
/// Observe writes to a small set of hot paths without requesting file data.
/// Rebind after rotation and close descriptors asynchronously on cancellation.
final class WriteMonitor {
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private let changed: (String) -> Void
    init(_ changed: @escaping (String) -> Void) { self.changed = changed }

    func follow(_ paths: Set<String>) {
        for (path, source) in sources where !paths.contains(path) {
            sources.removeValue(forKey: path)
            source.cancel()
        }
        for path in paths where sources[path] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main)
            source.setEventHandler { [weak self] in
                guard let self, let watch = self.sources[path], watch.handle == fd else { return }
                if !watch.data.isDisjoint(with: [.rename, .delete, .revoke]) {
                    self.sources[path] = nil
                    watch.cancel()
                }
                self.changed(path)
            }
            source.setCancelHandler { close(fd) }
            sources[path] = source
            source.resume()
        }
    }

    deinit { for source in sources.values { source.cancel() } }
}

/// Background discovery can produce more files than a burst of live events.
/// Consume a few at a time, leaving space for a hook to jump ahead between scans.
struct HistoryBatches {
    private var paths: [String] = []
    private var index = 0
    var isEmpty: Bool { index == paths.count }

    mutating func append(_ batch: [String]) { paths.append(contentsOf: batch) }

    mutating func next() -> [String] {
        guard !isEmpty else { return [] }
        let end = min(paths.count, index + 8)
        let batch = Array(paths[index..<end])
        index = end
        if isEmpty {
            index = 0
            paths.removeAll()
        }
        return batch
    }
}
