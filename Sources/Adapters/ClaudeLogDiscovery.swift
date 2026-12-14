import CoreServices
import Foundation

/// Called on the sampler's utility task. Keep only recent paths, never a copy
/// of the archive. Validate filesystem notifications against the scoped root.
final class ClaudeLogDiscovery: @unchecked Sendable {
    private struct Snapshot {
        let changes: Changes
        var files: [URL]
        let oldest: Date
        let scanned: Date
        var lastSeen: Date
    }

    private let lock = NSLock()
    private var snapshots: [String: Snapshot] = [:]
    private var scans = 0
    var scanCount: Int { lock.withLock { scans } }

    func evict(unseenSince date: Date) {
        lock.withLock { snapshots = snapshots.filter { $0.value.lastSeen >= date } }
    }

    func files(in root: URL, modifiedSince oldest: Date, now: Date) -> [URL] {
        lock.lock(); defer { lock.unlock() }
        // FSEvents reports /private/var even when Foundation returns /var.
        // Canonicalize the parent only: never follow a symlink at the root.
        guard let parent = Self.physicalPath(root.deletingLastPathComponent().path) else { return [] }
        let path = parent + "/" + root.lastPathComponent
        if let entry = snapshots[path], oldest >= entry.oldest, now >= entry.scanned,
           now.timeIntervalSince(entry.scanned) < 900, let changed = entry.changes.drain(),
           changed.allSatisfy({ $0.utf8.starts(with: (path + "/").utf8) }) {
            var files = Set(entry.files)
            let prefix = path + "/"
            for name in changed {
                let relative = name.dropFirst(prefix.count)
                guard !relative.split(separator: "/").contains(where: { $0.first == "." }) else { continue }
                files.insert(URL(fileURLWithPath: name, isDirectory: false))
            }
            // A directory can be replaced with a link before its event arrives.
            let current = files.filter { url in
                var st = stat()
                return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG
                    && st.st_flags & UInt32(UF_HIDDEN) == 0
                    && Double(st.st_mtimespec.tv_sec + 1) >= oldest.timeIntervalSince1970
                    && Self.physicalPath(url.path) == url.path
            }
            snapshots[path]?.lastSeen = now
            let result = Array(current)
            snapshots[path]?.files = result
            return result
        }

        // Arm before walking so writes during discovery also reach the next tick.
        // Restart on changes, including root moves, overflow and dropped events.
        let changes = Changes(path)
        scans += 1
        let result = Self.scan(path, modifiedSince: oldest)
        snapshots[path] = nil
        if let changes, result.complete {
            snapshots[path] = Snapshot(changes: changes, files: result.files, oldest: oldest,
                                       scanned: now, lastSeen: now)
        }
        return result.files
    }

    private static func physicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingUTF8: resolved)
    }

    /// fts supplies modification times without creating a Foundation URL and
    /// attribute dictionary for every old log. Never follow directory symlinks.
    static func scan(_ path: String, modifiedSince oldest: Date) -> (files: [URL], complete: Bool) {
        var files: [URL] = []
        let threshold = oldest.timeIntervalSince1970
        var complete = true
        path.withCString { start in
            let paths: [UnsafeMutablePointer<CChar>?] = [UnsafeMutablePointer(mutating: start), nil]
            guard let tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
                complete = false
                return
            }
            defer { fts_close(tree) }
            while let node = fts_read(tree) {
                let item = node.pointee
                switch Int32(item.fts_info) {
                case FTS_DNR, FTS_ERR, FTS_NS:
                    complete = false
                    continue
                case FTS_D, FTS_F: break
                default: continue
                }
                guard let stat = item.fts_statp?.pointee else { complete = false; continue }
                if item.fts_level > 0 && (item.fts_name == CChar(UInt8(ascii: ".")) || stat.st_flags & UInt32(UF_HIDDEN) != 0) {
                    if item.fts_info == FTS_D { fts_set(tree, node, FTS_SKIP) }
                    continue
                }
                guard item.fts_info == FTS_F,
                      Double(stat.st_mtimespec.tv_sec) + Double(stat.st_mtimespec.tv_nsec) / 1e9 >= threshold,
                      let name = String(validatingUTF8: item.fts_path), name.hasSuffix(".jsonl") else { continue }
                files.append(URL(fileURLWithPath: name, isDirectory: false))
            }
            if errno != 0 { complete = false }
        }
        return (files, complete)
    }

    /// Bound the pending set even if sampling pauses. Any loss of information
    /// forces a new physical walk instead of trusting a partial change list.
    private final class Changes {
        private final class Pending {
            let lock = NSLock()
            var paths: Set<String>? = []

            func record(_ count: Int, _ names: UnsafeMutableRawPointer,
                        _ flags: UnsafePointer<FSEventStreamEventFlags>) {
                lock.lock(); defer { lock.unlock() }
                guard paths != nil else { return }
                let values = names.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
                let reset = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
                    | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUnmount
                for i in 0..<count {
                    let bits = Int(flags[i])
                    let movedTree = bits & kFSEventStreamEventFlagItemIsDir != 0
                        && bits & kFSEventStreamEventFlagItemRenamed != 0
                    guard bits & reset == 0, !movedTree, let value = values[i],
                          let name = String(validatingUTF8: value) else { paths = nil; return }
                    if name.hasSuffix(".jsonl") { paths?.insert(name) }
                    if (paths?.count ?? 0) > 512 { paths = nil; return }
                }
            }
        }
        private let pending = Pending()
        private let stream: FSEventStreamRef
        func drain() -> Set<String>? {
            pending.lock.withLock {
                defer { pending.paths = [] }
                return pending.paths
            }
        }

        init?(_ path: String) {
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(pending).toOpaque(),
                retain: { UnsafeRawPointer(Unmanaged<Pending>.fromOpaque($0!).retain().toOpaque()) },
                release: { Unmanaged<Pending>.fromOpaque($0!).release() }, copyDescription: nil)
            let options = kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents
            guard let ref = FSEventStreamCreate(nil, { _, info, count, names, flags, _ in
                guard let info else { return }
                let pending = Unmanaged<Pending>.fromOpaque(info).takeUnretainedValue()
                pending.record(count, names, flags)
            }, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5, FSEventStreamCreateFlags(options)) else { return nil }
            FSEventStreamSetDispatchQueue(ref, .global(qos: .utility))
            guard FSEventStreamStart(ref) else {
                FSEventStreamInvalidate(ref)
                FSEventStreamRelease(ref)
                return nil
            }
            stream = ref
        }

        deinit {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
