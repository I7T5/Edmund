import Foundation
import Security

extension Notification.Name {
    /// A folder was granted: every editor and Read page that shows a local
    /// image may now be able to draw it.
    static let folderAccessGranted = Notification.Name("EdmundCore.folderAccessGranted")
}

/// Security-scoped folder grants for files *next to* a document — sibling
/// images and wiki-link targets.
///
/// Under the App Sandbox, opening `notes.md` grants `notes.md` only: a read of
/// `diagram.png` beside it is denied (the kernel logs `deny file-read-data`;
/// `fileExists` still answers true, so callers must ask `covers(_:)` rather
/// than stat the file). The user picks the folder once in an `NSOpenPanel`
/// (`EditorTextView.requestFolderAccess`); the app-scoped bookmark lives in
/// UserDefaults and covers every document in that folder, on every launch.
///
/// Stored grants are resolved lazily on the first query and their security
/// scope is started once for the life of the process — never stopped. A user
/// grants a handful of folders at most, and stopping would race with
/// documents still open in them.
///
/// Folders the entitlements already open (Documents/Desktop/Downloads on the
/// GitHub build; none on MAS) count as covered without a grant.
///
/// Unsandboxed builds (`--variant adhoc`): `isSandboxed` is false, every
/// folder counts as covered, and `grant` is a no-op.
public enum FolderAccess {

    /// The sandbox sets this in the environment of every sandboxed process.
    public static let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    static let defaultsKey = "folderGrants"

    // ponytail: main-thread only (styling + panel completions), same as ThemeStore.
    /// Standardized folder path → URL whose security scope is active.
    nonisolated(unsafe) private static var active: [String: URL] = [:]
    nonisolated(unsafe) private static var loadedStored = false

    /// True when `url` sits in a granted or entitled folder (or the build isn't sandboxed).
    public static func covers(_ url: URL) -> Bool {
        guard isSandboxed else { return true }
        loadStored()
        return folder(covering: url.standardizedFileURL.path, in: entitledFolders + Array(active.keys)) != nil
    }

    /// The real home, from passwd — `homeDirectoryForCurrentUser` is the
    /// container when sandboxed.
    static let realHome = String(cString: getpwuid(getuid()).pointee.pw_dir)

    /// Home folders the code signature's entitlements open. Read from the
    /// running signature so the two entitlements files never need mirroring
    /// here.
    static let entitledFolders: [String] = {
        guard let task = SecTaskCreateFromSelf(nil) else { return [] }
        let home = realHome
        var folders: [String] = []
        if SecTaskCopyValueForEntitlement(task, "com.apple.security.files.downloads.read-write" as CFString, nil) as? Bool == true {
            folders.append(home + "/Downloads")
        }
        for key in ["com.apple.security.temporary-exception.files.home-relative-path.read-write",
                    "com.apple.security.temporary-exception.files.home-relative-path.read-only"] {
            let paths = SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? [String] ?? []
            folders += paths.map { home + $0 }
        }
        return folders
    }()

    /// Stores an app-scoped bookmark for `folder` and starts access. `folder`
    /// must come from an open panel (that's what makes the bookmark creatable).
    public static func grant(_ folder: URL) {
        guard isSandboxed else { return }
        loadStored()
        guard let data = try? folder.bookmarkData(options: .withSecurityScope,
                                                  includingResourceValuesForKeys: nil,
                                                  relativeTo: nil) else { return }
        _ = folder.startAccessingSecurityScopedResource()
        active[folder.standardizedFileURL.path] = folder
        var stored = UserDefaults.standard.array(forKey: defaultsKey) as? [Data] ?? []
        stored.append(data)
        UserDefaults.standard.set(stored, forKey: defaultsKey)
        NotificationCenter.default.post(name: .folderAccessGranted, object: nil)
    }

    /// The granted folder that contains `path` (or is `path`), by path prefix
    /// on whole components — `/a/b` covers `/a/b/c.png`, not `/a/bc.png`.
    static func folder(covering path: String, in granted: [String]) -> String? {
        granted.first { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    /// The one folder to ask for so a document in `documentFolder` can show
    /// `files`: the nearest folder holding both, so `../images/a.png` doesn't
    /// need a second question. The document picks these paths, so a file that
    /// would widen the offer to something like the home folder is left out
    /// (`isTooBroad`); the result then doesn't cover it.
    static func folderToOffer(documentFolder: URL, files: [URL], home: String = realHome) -> URL {
        let start = documentFolder.standardizedFileURL.pathComponents
        var offer = start
        for file in files {
            let folder = file.standardizedFileURL.deletingLastPathComponent().pathComponents
            let shared = zip(offer, folder).prefix { $0 == $1 }.map(\.0)
            if shared.count < offer.count, !isTooBroad(shared, home: home) { offer = shared }
        }
        guard offer.count < start.count else { return documentFolder }
        return URL(fileURLWithPath: NSString.path(withComponents: offer), isDirectory: true)
    }

    /// A folder too general to offer on a document's say-so: the home folder,
    /// its direct children (`~/Projects` holds unrelated work), anything in
    /// `~/Library` except folders inside iCloud Drive, and the top two levels
    /// of the disk (`/Volumes/Disk`).
    private static func isTooBroad(_ folder: [String], home: String) -> Bool {
        let home = URL(fileURLWithPath: home).standardizedFileURL.pathComponents
        let library = home + ["Library"]
        let iCloudDrive = library + ["Mobile Documents", "com~apple~CloudDocs"]
        if folder.starts(with: iCloudDrive) { return folder.count == iCloudDrive.count }
        if folder.starts(with: library) { return true }
        if folder.starts(with: home) { return folder.count < home.count + 2 }
        return folder.count < 4   // "/" counts as a component
    }

    /// Resolves every stored bookmark once, starting its scope. A bookmark that
    /// no longer resolves is dropped; a stale one is re-created from the
    /// resolved URL so it keeps working after the folder moved.
    private static func loadStored() {
        guard !loadedStored else { return }
        loadedStored = true
        let stored = UserDefaults.standard.array(forKey: defaultsKey) as? [Data] ?? []
        var kept: [Data] = []
        for data in stored {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
                  url.startAccessingSecurityScopedResource() else { continue }
            active[url.standardizedFileURL.path] = url
            let fresh = stale ? try? url.bookmarkData(options: .withSecurityScope,
                                                      includingResourceValuesForKeys: nil,
                                                      relativeTo: nil) : nil
            kept.append(fresh ?? data)
        }
        if kept != stored { UserDefaults.standard.set(kept, forKey: defaultsKey) }
    }
}
