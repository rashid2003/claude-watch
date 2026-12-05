import Darwin
import Foundation

/// Directory listings kept by each directory's modification time. A folder's mtime changes when an
/// entry is added, removed or renamed in it (not when a file in it grows), so an unchanged mtime
/// means the cached names are still right and costs one `stat` instead of a listing.
final class DirectoryListings {
    private var cache: [String: (sec: Int, nsec: Int, names: [String])] = [:]
    private var seen = Set<String>()
    /// Bumped whenever a listing is read fresh or a cached folder disappears.
    private(set) var changes = 0

    /// Starts a walk: folders not visited before `endPass` are forgotten.
    func beginPass() { seen.removeAll(keepingCapacity: true) }

    func endPass() {
        guard cache.count != seen.count else { return }
        let before = cache.count
        cache = cache.filter { seen.contains($0.key) }
        if cache.count != before { changes += 1 }
    }

    /// The names in `path` (empty when it isn't a readable folder).
    func names(_ path: String) -> [String] {
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else {
            if cache.removeValue(forKey: path) != nil { changes += 1 }   // it went away
            return []
        }
        seen.insert(path)
        let m = st.st_mtimespec
        if let c = cache[path], c.sec == m.tv_sec, c.nsec == m.tv_nsec { return c.names }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        cache[path] = (m.tv_sec, m.tv_nsec, names)
        changes += 1
        return names
    }
}

/// Finds every transcript under the CLI config dirs' `projects/` folders: `<project>/<id>.jsonl`
/// (main) and `<project>/<id>/subagents/*.jsonl`. With thousands of transcripts, listing every folder
/// each time took seconds; now only folders whose mtime moved are listed again, and a projects dir
/// whose folders didn't change reuses its map (only copied chats are re-compared, by transcript mtime).
final class TranscriptLocator {
    private let listings = DirectoryListings()
    private var perRoot: [String: [String: [URL]]] = [:]

    /// cliSessionId -> files (main first), merged across `projectsDirs` (see `TranscriptScanner.merge`).
    func locate(_ projectsDirs: [URL]) -> [String: [URL]] {
        listings.beginPass()
        var maps: [[String: [URL]]] = []
        for projects in projectsDirs {
            let root = projects.path
            let before = listings.changes
            // Walk (stat each folder; list only the changed ones), keeping what to build from.
            var walk: [(dir: String, entries: [String], subagents: [String: [String]])] = []
            for project in listings.names(root) {
                let dir = root + "/" + project
                let entries = listings.names(dir)
                var subs: [String: [String]] = [:]
                for e in entries where e.count == 36 && !e.hasSuffix(".jsonl") {
                    let names = listings.names(dir + "/" + e + "/subagents")
                    if !names.isEmpty { subs[e] = names }
                }
                if !entries.isEmpty { walk.append((dir, entries, subs)) }
            }
            if listings.changes == before, let cached = perRoot[root] { maps.append(cached); continue }
            var own: [String: [URL]] = [:]
            for w in walk {
                for entry in w.entries {
                    if entry.hasSuffix(".jsonl") {
                        own[String(entry.dropLast(6)), default: []]
                            .insert(URL(fileURLWithPath: w.dir + "/" + entry, isDirectory: false), at: 0)
                    } else if let subs = w.subagents[entry] {
                        let sub = w.dir + "/" + entry + "/subagents/"
                        for f in subs where f.hasSuffix(".jsonl") {
                            own[entry, default: []].append(URL(fileURLWithPath: sub + f, isDirectory: false))
                        }
                    }
                }
            }
            perRoot[root] = own
            maps.append(own)
        }
        listings.endPass()
        let roots = Set(projectsDirs.map(\.path))
        perRoot = perRoot.filter { roots.contains($0.key) }
        return TranscriptScanner.merge(maps)
    }
}

/// `stat` without Foundation's attribute dictionary (several times faster; it runs for every
/// transcript on every poll).
enum FileStat {
    static func get(_ path: String) -> (size: UInt64, mtime: Date, isDir: Bool)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let m = st.st_mtimespec
        return (UInt64(max(0, st.st_size)), Date(timeIntervalSince1970: Double(m.tv_sec) + Double(m.tv_nsec) / 1e9),
                st.st_mode & S_IFMT == S_IFDIR)
    }

    static func mtime(_ path: String) -> Date? { get(path)?.mtime }
}
