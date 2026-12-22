// Watches git repositories under a set of root folders and reports activity.
//
// No git process is needed to notice events: every repository keeps a reflog in
// .git/logs/HEAD (commits, checkouts, merges, rebases, resets) and one per remote
// branch in .git/logs/refs/remotes/<remote>/<branch> ("update by push"). Tailing
// those files every couple of seconds is cheap and instant. `git` itself is only
// run for optional enrichment (commit size) and for the periodic dirty-file count.

import Foundation

struct GitEvent {
    // git: commit, amend, merge, push, checkout, rebase, rebase-done, pull, stash, reset, cherry-pick
    // ci: test-failed, test-passed, deploy-started, deploy-finished, deploy-failed; misc: say
    var kind: String
    var repo: String
    var branch: String
    var message: String
    var hash: String
    var insertions = 0
    var deletions = 0
    var files = 0
    var count = 0
    var target = ""
    var name = ""
    var tests: [String] = []
    var commitsToday = 0
    var pushesToday = 0

    var asDictionary: [String: Any] {
        ["kind": kind, "repo": repo, "branch": branch, "message": message, "hash": hash,
         "insertions": insertions, "deletions": deletions, "files": files,
         "count": count, "target": target, "name": name, "tests": tests,
         "commitsToday": commitsToday, "pushesToday": pushesToday]
    }
}

struct WatchedRepo {
    let workTree: URL
    let slug: String?   // "owner/repo" when origin points at github.com
    let lastActivity: Date
}

struct GitStatus {
    var repo: String
    var branch: String
    var dirty: Int
    var minutesSinceCommit: Int
    var commitsToday = 0
    var pushesToday = 0

    var asDictionary: [String: Any] {
        ["repo": repo, "branch": branch, "dirty": dirty, "minutesSinceCommit": minutesSinceCommit,
         "commitsToday": commitsToday, "pushesToday": pushesToday]
    }
}

final class GitWatcher {
    private struct Tracked {
        let workTree: URL
        let gitDir: URL
        var headLogSize: UInt64
        var stashLogSize: UInt64
        var worktreeLogSizes: [String: UInt64]
        var remoteLogSizes: [String: UInt64]
        var lastCommitDate: Date?
        var lastActivity: Date
        var slug: String?
        let headLog: URL
        let stashLog: URL
        var name: String { workTree.lastPathComponent }

        init(workTree: URL, gitDir: URL, headLogSize: UInt64, stashLogSize: UInt64, worktreeLogSizes: [String: UInt64],
             remoteLogSizes: [String: UInt64], lastCommitDate: Date?, lastActivity: Date, slug: String?) {
            self.workTree = workTree
            self.gitDir = gitDir
            self.headLogSize = headLogSize
            self.stashLogSize = stashLogSize
            self.worktreeLogSizes = worktreeLogSizes
            self.remoteLogSizes = remoteLogSizes
            self.lastCommitDate = lastCommitDate
            self.lastActivity = lastActivity
            self.slug = slug
            headLog = gitDir.appendingPathComponent("logs/HEAD")
            stashLog = gitDir.appendingPathComponent("logs/refs/stash")
        }
    }

    private static let rootsKey = "gitExtraRoots"
    private static let cacheKey = "gitRepoCache"
    private static let todayKey = "gitToday"
    private static let maxDepth = 7
    private static let skippedDirectories: Set<String> = [
        "node_modules", ".venv", "venv", "env", "Library", ".Trash", ".Trashes", "build", "dist", "target", "out", "Pods",
        "DerivedData", ".next", ".nuxt", ".turbo", ".cache", ".npm", ".cargo", ".rustup", ".gradle", ".m2", ".pub-cache",
        ".cocoapods", "Applications", "Pictures", "Music", "Movies", "Public", "vendor", "site-packages", "__pycache__",
        ".Spotlight-V100", ".fseventsd", ".DocumentRevisionsV100", ".TemporaryItems", "Caches", "CloudStorage",
    ]

    private(set) var extraRoots: [URL]
    private(set) var lastScan: Date?
    private(set) var scanning = false
    private var tracked: [String: Tracked] = [:]
    private let queue = DispatchQueue(label: "app.bitling.git", qos: .utility)
    private var pollTimer: Timer?
    private var scanTimer: Timer?
    private var statusTimer: Timer?
    private var lastActiveRepo: String?

    private(set) var commitsToday = 0
    private(set) var pushesToday = 0
    private var todayKey = ""
    /// Hashes already counted today. One commit is reachable through several reflogs (a linked
    /// worktree's own log, and the main repository's scan of every worktree), so counting events
    /// rather than commits counted it once per path.
    private var countedToday = Set<String>()
    private(set) var lastEventSummary = "nothing yet"

    var onEvent: ((GitEvent) -> Void)?
    var onStatus: ((GitStatus) -> Void)?

    var repositoryCount: Int { queue.sync { tracked.count } }

    func repositories() -> [WatchedRepo] {
        queue.sync { tracked.values.map { WatchedRepo(workTree: $0.workTree, slug: $0.slug, lastActivity: $0.lastActivity) } }
    }

    private static func githubSlug(gitDir: URL) -> String? {
        var configURL = gitDir.appendingPathComponent("config")
        if !FileManager.default.fileExists(atPath: configURL.path),
           let common = try? String(contentsOf: gitDir.appendingPathComponent("commondir"), encoding: .utf8) {
            let path = common.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = path.hasPrefix("/") ? URL(fileURLWithPath: path) : gitDir.appendingPathComponent(path)
            configURL = base.standardizedFileURL.appendingPathComponent("config")
        }
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return nil }
        var inOrigin = false
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inOrigin = line == "[remote \"origin\"]"; continue }
            guard inOrigin, line.hasPrefix("url") else { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let url = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard let range = url.range(of: "github.com") else { return nil }
            var rest = String(url[range.upperBound...])
            if rest.hasPrefix(":") || rest.hasPrefix("/") { rest.removeFirst() }
            if rest.hasSuffix(".git") { rest.removeLast(4) }
            let parts = rest.split(separator: "/")
            return parts.count == 2 ? "\(parts[0])/\(parts[1])" : nil
        }
        return nil
    }

    /// Everything scanned: the home folder, every mounted volume, and any folders added by hand.
    var roots: [URL] { Self.deviceRoots() + extraRoots }

    init() {
        let defaults = UserDefaults.standard
        extraRoots = (defaults.array(forKey: Self.rootsKey) as? [String] ?? []).map { URL(fileURLWithPath: $0) }
        if let today = defaults.dictionary(forKey: Self.todayKey),
           let day = today["day"] as? String, day == Self.dayString() {
            pushesToday = today["pushes"] as? Int ?? 0
            // A count saved without hashes predates de-duplication and was inflated: start over
            // and let seedToday() rebuild it from the reflogs.
            if let hashes = today["hashes"] as? [String] {
                countedToday = Set(hashes)
                commitsToday = today["commits"] as? Int ?? hashes.count
            }
        }
        todayKey = Self.dayString()
    }

    private static func deviceRoots() -> [URL] {
        var roots = [FileManager.default.homeDirectoryForCurrentUser]
        let fm = FileManager.default
        if let volumes = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
            for volume in volumes {
                let values = try? volume.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                // The boot volume appears here as a link to "/"; skip it, the home folder covers it.
                if (try? fm.destinationOfSymbolicLink(atPath: volume.path)) == "/" { continue }
                if volume.resolvingSymlinksInPath().path == "/" { continue }
                roots.append(volume)
            }
        }
        return roots
    }

    private static func dayString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    // MARK: Lifecycle

    func start() {
        queue.async {
            self.primeFromCache()
            self.scan()
            self.seedToday()
        }
        pollTimer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.queue.async { self?.poll() }
        }
        scanTimer = Timer(timeInterval: 600.0, repeats: true) { [weak self] _ in
            self?.queue.async { self?.scan() }
        }
        statusTimer = Timer(timeInterval: 20.0, repeats: true) { [weak self] _ in
            self?.queue.async { self?.reportStatus() }
        }
        for timer in [pollTimer!, scanTimer!, statusTimer!] { RunLoop.main.add(timer, forMode: .common) }
    }

    func addRoot(_ url: URL) {
        guard !roots.contains(where: { $0.path == url.path }) else { return }
        extraRoots.append(url)
        saveRoots()
        queue.async { self.scan() }
    }

    func removeRoot(_ url: URL) {
        extraRoots.removeAll { $0.path == url.path }
        saveRoots()
        queue.async {
            self.tracked = self.tracked.filter { entry in
                self.roots.contains { entry.key.hasPrefix($0.path) }
            }
            self.saveCache()
        }
    }

    func rescan() {
        queue.async { self.scan() }
    }

    private func saveRoots() {
        UserDefaults.standard.set(extraRoots.map { $0.path }, forKey: Self.rootsKey)
    }

    func primeFromCache() {
        guard let cached = UserDefaults.standard.array(forKey: Self.cacheKey) as? [String] else { return }
        for path in cached {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            register(workTree: URL(fileURLWithPath: path))
        }
    }

    private func saveCache() {
        UserDefaults.standard.set(Array(tracked.keys).sorted(), forKey: Self.cacheKey)
    }

    private func bumpToday(commits: Int = 0, pushes: Int = 0) {
        let day = Self.dayString()
        if day != todayKey { todayKey = day; commitsToday = 0; pushesToday = 0; countedToday = [] }
        commitsToday += commits
        pushesToday += pushes
        UserDefaults.standard.set(["day": day, "commits": commitsToday, "pushes": pushesToday, "hashes": Array(countedToday)], forKey: Self.todayKey)
    }

    /// Counts a commit once, however many reflogs mention it. A commit with no hash cannot be
    /// told apart, so it is counted as it arrives.
    private func countCommit(_ hash: String) {
        if !hash.isEmpty {
            if Self.dayString() != todayKey { bumpToday() }
            guard countedToday.insert(String(hash.prefix(12))).inserted else { return }
        }
        bumpToday(commits: 1)
    }

    /// The reflog message prefixes that mean "a commit landed", the same ones classify() reports.
    private static let commitMessagePrefixes = ["commit:", "commit (initial):", "commit (merge):", "merge ", "cherry-pick:"]

    /// Rebuilds today's commit count from the reflogs, so it is right after a restart and
    /// includes commits made while Bitling was not running. Runs on the git queue.
    func seedToday() {
        let midnight = Calendar.current.startOfDay(for: Date())
        for repo in tracked.values {
            var logs = [repo.gitDir.appendingPathComponent("logs/HEAD")]
            let worktrees = repo.gitDir.appendingPathComponent("worktrees")
            for entry in (try? FileManager.default.contentsOfDirectory(at: worktrees, includingPropertiesForKeys: nil)) ?? [] {
                logs.append(entry.appendingPathComponent("logs/HEAD"))
            }
            for log in logs {
                // Today's lines are at the end; the first line of a tail read may be cut off.
                let size = fileSize(log)
                for raw in readTail(log, from: size > 512_000 ? size - 512_000 : 0).split(separator: "\n") {
                    guard let line = Self.parseReflogLine(String(raw)), line.date >= midnight, line.newHash.count >= 40,
                          Self.commitMessagePrefixes.contains(where: { line.message.hasPrefix($0) }) else { continue }
                    countCommit(line.newHash)
                }
            }
        }
    }

    // MARK: Discovery

    private func scan() {
        guard !scanning else { return }
        scanning = true
        let before = Set(tracked.keys)
        for root in roots { scanDirectory(root, depth: 0) }
        // Drop repositories that vanished (deleted, or on an unplugged volume).
        tracked = tracked.filter { FileManager.default.fileExists(atPath: $0.value.gitDir.path) }
        if Set(tracked.keys) != before { saveCache() }
        lastScan = Date()
        scanning = false
    }

    private func scanDirectory(_ dir: URL, depth: Int) {
        guard depth <= Self.maxDepth else { return }
        let fm = FileManager.default
        let gitEntry = dir.appendingPathComponent(".git")
        if fm.fileExists(atPath: gitEntry.path) {
            register(workTree: dir)
            return
        }
        guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
        for child in children {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            if Self.skippedDirectories.contains(child.lastPathComponent) { continue }
            scanDirectory(child, depth: depth + 1)
        }
    }

    private func resolveGitDir(workTree: URL) -> URL? {
        let entry = workTree.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue { return entry }
        // Worktrees and submodules keep a pointer file: "gitdir: <path>"
        guard let text = try? String(contentsOf: entry, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("gitdir:") else { return nil }
        let raw = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let url = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : workTree.appendingPathComponent(raw)
        return url.standardizedFileURL
    }

    private func register(workTree: URL) {
        let key = workTree.path
        guard tracked[key] == nil, let gitDir = resolveGitDir(workTree: workTree) else { return }
        let headLog = gitDir.appendingPathComponent("logs/HEAD")
        let entry = Tracked(
            workTree: workTree, gitDir: gitDir,
            headLogSize: fileSize(headLog),
            stashLogSize: fileSize(gitDir.appendingPathComponent("logs/refs/stash")),
            worktreeLogSizes: worktreeLogSizes(gitDir),
            remoteLogSizes: remoteLogSizes(gitDir),
            lastCommitDate: lastReflogDate(headLog),
            lastActivity: (try? headLog.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast,
            slug: Self.githubSlug(gitDir: gitDir)
        )
        tracked[key] = entry
    }

    // MARK: Polling

    private func fileSize(_ url: URL) -> UInt64 {
        // Plain stat: FileManager also reads every extended attribute, which is most of the cost
        // of a check that runs over every repository every two seconds.
        var info = stat()
        return stat(url.path, &info) == 0 ? UInt64(info.st_size) : 0
    }

    /// Linked worktrees keep their own HEAD reflog under `.git/worktrees/<name>/logs/HEAD`;
    /// the main `logs/HEAD` never sees their commits. Agents that do their work in a
    /// worktree (`.claude/worktrees/...`) were therefore invisible here twice over: the
    /// worktree directory itself is under a dot-folder, which the scan skips, and its
    /// commits never touch the reflog this repo does watch. Pushes still showed up, because
    /// remote reflogs live in the shared common dir - hence "0 commits, 2 pushes".
    private func worktreeLogSizes(_ gitDir: URL) -> [String: UInt64] {
        var sizes: [String: UInt64] = [:]
        let base = gitDir.appendingPathComponent("worktrees")
        guard let entries = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return sizes }
        for entry in entries {
            let log = entry.appendingPathComponent("logs/HEAD")
            let size = fileSize(log)
            if size > 0 { sizes[log.path] = size }
        }
        return sizes
    }

    private func remoteLogSizes(_ gitDir: URL) -> [String: UInt64] {
        var sizes: [String: UInt64] = [:]
        let base = gitDir.appendingPathComponent("logs/refs/remotes").path
        guard let enumerator = FileManager.default.enumerator(atPath: base) else { return sizes }
        for case let name as String in enumerator {
            let path = "\(base)/\(name)"
            var info = stat()
            guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            sizes[path] = UInt64(info.st_size)
        }
        return sizes
    }

    private func readTail(_ url: URL, from offset: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: offset)
            let data = try handle.readToEnd() ?? Data()
            return String(decoding: data, as: UTF8.self)
        } catch { return "" }
    }

    private func lastReflogDate(_ url: URL) -> Date? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        guard let line = text.split(separator: "\n").last else { return nil }
        return Self.parseReflogLine(String(line))?.date
    }

    private struct ReflogLine {
        let oldHash: String
        let newHash: String
        let date: Date
        let message: String
    }

    private static func parseReflogLine(_ line: String) -> ReflogLine? {
        // "<old> <new> Name <email> <unix-ts> <tz>\t<message>", except the trailing tab and
        // message are optional: a ref update performed with no reflog message (plain
        // `git update-ref`, and anything driving git through a library rather than the
        // porcelain) writes the line ending at the timezone. Those are still real HEAD
        // moves - requiring the tab here silently discarded every one of them, so commits
        // made by such a tool never reached the counters at all.
        let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        let head = parts[0].split(separator: " ")
        guard head.count >= 4 else { return nil }
        let tsIndex = head.count - 2
        let ts = TimeInterval(head[tsIndex]) ?? 0
        return ReflogLine(oldHash: String(head[0]), newHash: String(head[1]), date: Date(timeIntervalSince1970: ts),
                          message: parts.count == 2 ? String(parts[1]) : "")
    }

    private func currentBranch(_ gitDir: URL) -> String {
        guard let text = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8) else { return "" }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("ref: refs/heads/") { return String(line.dropFirst("ref: refs/heads/".count)) }
        return "detached"
    }

    private var pollCount = 0
    /// Reflogs are history files. Anything written before the watcher started has already
    /// happened and must never be reported again, whatever order the files are noticed in.
    private let watchingSince = Date()

    private func poll() {
        pollCount += 1
        for key in Array(tracked.keys) {
            guard var repo = tracked[key] else { continue }
            // A quiet repository costs two file checks and nothing else.
            let listingDue = pollCount % (Date().timeIntervalSince(repo.lastActivity) < 15 * 60 ? 3 : 15) == 0
            if !listingDue, fileSize(repo.headLog) == repo.headLogSize, fileSize(repo.stashLog) == repo.stashLogSize { continue }
            // `git stash` rewrites HEAD with a "reset: moving to HEAD" reflog line; report the stash, not a reset.
            let stashLog = repo.stashLog
            let stashSize = fileSize(stashLog)
            let stashed = stashSize > repo.stashLogSize
            repo.stashLogSize = stashSize
            if stashed {
                repo.lastActivity = Date()
                lastActiveRepo = key
                emit(GitEvent(kind: "stash", repo: repo.name, branch: currentBranch(repo.gitDir), message: "", hash: ""))
            }

            let headLog = repo.headLog
            let size = fileSize(headLog)
            if size < repo.headLogSize { repo.headLogSize = size }
            if size > repo.headLogSize {
                let text = readTail(headLog, from: repo.headLogSize)
                repo.headLogSize = size
                repo.lastActivity = Date()
                lastActiveRepo = key
                for raw in text.split(separator: "\n") {
                    guard let line = Self.parseReflogLine(String(raw)) else { continue }
                    repo.lastCommitDate = line.date
                    guard line.date > watchingSince else { continue }
                    guard let event = classify(line, repo: repo) else { continue }
                    if stashed && event.kind == "reset" { continue }
                    emit(event)
                }
            }

            // Worktree and remote reflogs both cost a directory listing, so they share the
            // same cadence: every third poll (6 seconds) for repos active in the last 15
            // minutes, every 30 seconds otherwise.
            let recentlyActive = Date().timeIntervalSince(repo.lastActivity) < 15 * 60
            if pollCount % (recentlyActive ? 3 : 15) != 0 { tracked[key] = repo; continue }

            // Linked worktrees: same treatment as HEAD, one reflog per live worktree.
            let worktreeSizes = worktreeLogSizes(repo.gitDir)
            for (path, newSize) in worktreeSizes {
                guard let old = repo.worktreeLogSizes[path] else { continue }   // first sighting: baseline only
                guard newSize > old else { continue }
                let text = readTail(URL(fileURLWithPath: path), from: old)
                for raw in text.split(separator: "\n") {
                    guard let line = Self.parseReflogLine(String(raw)) else { continue }
                    guard line.date > watchingSince else { continue }
                    guard let event = classify(line, repo: repo) else { continue }
                    repo.lastActivity = Date()
                    lastActiveRepo = key
                    emit(event)
                }
            }
            repo.worktreeLogSizes = worktreeSizes

            let remoteSizes = remoteLogSizes(repo.gitDir)
            for (path, newSize) in remoteSizes {
                let url = URL(fileURLWithPath: path)
                let start: UInt64
                if let old = repo.remoteLogSizes[path] {
                    guard newSize > old else { continue }
                    start = old
                } else {
                    // First sighting: read the whole file, but the timestamp filter below
                    // keeps everything that predates this session out of the counters.
                    start = 0
                }
                let text = readTail(url, from: start)
                for raw in text.split(separator: "\n") {
                    guard let line = Self.parseReflogLine(String(raw)), line.message.hasPrefix("update by push") else { continue }
                    guard line.date > watchingSince else { continue }
                    let branch = URL(fileURLWithPath: path).lastPathComponent
                    repo.lastActivity = Date()
                    lastActiveRepo = key
                    emit(GitEvent(kind: "push", repo: repo.name, branch: branch, message: "", hash: line.newHash))
                }
            }
            repo.remoteLogSizes = remoteSizes
            tracked[key] = repo
        }
    }

    private func classify(_ line: ReflogLine, repo: Tracked) -> GitEvent? {
        let msg = line.message
        let branch = currentBranch(repo.gitDir)
        func after(_ prefix: String) -> String {
            String(msg.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        var event: GitEvent?
        if msg.isEmpty {
            // No action text to read, so ask the objects what happened: if the old tip is a
            // parent of the new one, HEAD grew by a commit; anything else is just HEAD being
            // moved around (a checkout or reset) and is not worth reporting. One git call,
            // and only on this rare path.
            guard let out = runGit(["log", "-1", "--format=%P%n%s", line.newHash], in: repo.workTree) else { return nil }
            let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
            let parents = lines.first.map { $0.split(separator: " ").map(String.init) } ?? []
            guard parents.contains(where: { $0.hasPrefix(line.oldHash) || line.oldHash.hasPrefix($0) }) else { return nil }
            let subject = lines.count > 1 ? String(lines[1]) : ""
            event = GitEvent(kind: parents.count > 1 ? "merge" : "commit", repo: repo.name, branch: branch,
                             message: subject, hash: line.newHash)
        } else if msg.hasPrefix("commit (amend):") {
            event = GitEvent(kind: "amend", repo: repo.name, branch: branch, message: after("commit (amend):"), hash: line.newHash)
        } else if msg.hasPrefix("commit (initial):") {
            event = GitEvent(kind: "commit", repo: repo.name, branch: branch, message: after("commit (initial):"), hash: line.newHash)
        } else if msg.hasPrefix("commit (merge):") {
            event = GitEvent(kind: "merge", repo: repo.name, branch: branch, message: after("commit (merge):"), hash: line.newHash)
        } else if msg.hasPrefix("commit:") {
            event = GitEvent(kind: "commit", repo: repo.name, branch: branch, message: after("commit:"), hash: line.newHash)
        } else if msg.hasPrefix("checkout: moving from") {
            let target = msg.components(separatedBy: " to ").last ?? branch
            event = GitEvent(kind: "checkout", repo: repo.name, branch: target, message: "", hash: line.newHash)
        } else if msg.hasPrefix("merge ") {
            event = GitEvent(kind: "merge", repo: repo.name, branch: branch, message: msg, hash: line.newHash)
        } else if msg.hasPrefix("pull") {
            event = GitEvent(kind: "pull", repo: repo.name, branch: branch, message: msg, hash: line.newHash)
        } else if msg.hasPrefix("rebase") && msg.contains("(start)") {
            event = GitEvent(kind: "rebase", repo: repo.name, branch: branch, message: msg, hash: line.newHash)
        } else if msg.hasPrefix("rebase") && msg.contains("(finish)") {
            event = GitEvent(kind: "rebase-done", repo: repo.name, branch: branch, message: msg, hash: line.newHash)
        } else if msg.hasPrefix("reset:") {
            event = GitEvent(kind: "reset", repo: repo.name, branch: branch, message: after("reset:"), hash: line.newHash)
        } else if msg.hasPrefix("cherry-pick:") {
            event = GitEvent(kind: "cherry-pick", repo: repo.name, branch: branch, message: after("cherry-pick:"), hash: line.newHash)
        }
        guard var result = event else { return nil }
        if ["commit", "amend", "merge", "cherry-pick"].contains(result.kind), !result.hash.isEmpty {
            let stat = commitStat(workTree: repo.workTree, hash: result.hash)
            result.files = stat.files
            result.insertions = stat.insertions
            result.deletions = stat.deletions
        }
        return result
    }

    private func emit(_ event: GitEvent) {
        var ev = event
        switch ev.kind {
        case "commit", "merge", "cherry-pick": countCommit(ev.hash)
        case "push": bumpToday(pushes: 1)
        default: bumpToday()
        }
        ev.commitsToday = commitsToday
        ev.pushesToday = pushesToday
        lastEventSummary = "\(ev.kind) in \(ev.repo)" + (ev.branch.isEmpty ? "" : " (\(ev.branch))")
        DispatchQueue.main.async { self.onEvent?(ev) }
    }

    // MARK: git subprocess helpers

    private func runGit(_ arguments: [String], in workTree: URL) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", workTree.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env
        do { try process.run() } catch { return nil }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        queue.asyncAfter(deadline: .now() + 5, execute: deadline)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func commitStat(workTree: URL, hash: String) -> (files: Int, insertions: Int, deletions: Int) {
        guard let out = runGit(["show", "--shortstat", "--format=", hash], in: workTree) else { return (0, 0, 0) }
        // " 3 files changed, 120 insertions(+), 4 deletions(-)"
        func number(before word: String) -> Int {
            guard let range = out.range(of: word) else { return 0 }
            let prefix = out[..<range.lowerBound]
            let digits = prefix.reversed().drop(while: { $0 == " " }).prefix(while: { $0.isNumber })
            return Int(String(digits.reversed())) ?? 0
        }
        return (number(before: " file"), number(before: " insertion"), number(before: " deletion"))
    }

    private func reportStatus() {
        let candidate = lastActiveRepo.flatMap { tracked[$0] } ?? tracked.values.max { $0.lastActivity < $1.lastActivity }
        guard let repo = candidate else { return }
        let out = runGit(["status", "--porcelain", "--untracked-files=no"], in: repo.workTree) ?? ""
        let dirty = out.split(separator: "\n").count
        let minutes = repo.lastCommitDate.map { Int(Date().timeIntervalSince($0) / 60) } ?? -1
        let status = GitStatus(repo: repo.name, branch: currentBranch(repo.gitDir), dirty: dirty, minutesSinceCommit: minutes, commitsToday: commitsToday, pushesToday: pushesToday)
        DispatchQueue.main.async { self.onStatus?(status) }
    }
}
