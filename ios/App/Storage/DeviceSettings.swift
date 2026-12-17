import Foundation

/// This iPhone's own app settings (not shared with the widgets): the chosen folder and database, and the
/// opt-in privacy switches. Hiding names lives in CoachStore, because widgets and nudges read it too.
enum DeviceSettings {
    private static var store: UserDefaults { .standard }

    /// Settings → Privacy: require Face ID or the passcode. Off by default.
    static var lock: Bool {
        get { store.bool(forKey: "device.lock") }
        set { store.set(newValue, forKey: "device.lock") }
    }
    /// Settings → Privacy: hide the app from screen recording and the app switcher. Off by default.
    static var secure: Bool {
        get { store.bool(forKey: "device.secure") }
        set { store.set(newValue, forKey: "device.secure") }
    }
    /// The database file chosen in the folder, by name.
    static var name: String? {
        get { store.string(forKey: "device.name") }
        set { store.set(newValue, forKey: "device.name") }
    }
    /// Bookmark of the chosen folder: keeps access to it across launches.
    static var folderBookmark: Data? {
        get { store.data(forKey: "device.folder") }
        set { store.set(newValue, forKey: "device.folder") }
    }
}

/// The chosen folder, kept open (security-scoped) while the app runs: one for the whole process, shared by
/// the page's file actions and the background streak check.
final class FolderAccess {
    static let shared = FolderAccess()
    private let lock = NSRecursiveLock()
    private var url: URL?
    private var scoped = false

    private init() {}

    /// nil until a folder is chosen.
    func current() throws -> LocalFolder? {
        lock.lock()
        defer { lock.unlock() }
        if let url { return try LocalFolder(url) }
        guard let bookmark = DeviceSettings.folderBookmark else { return nil }
        var stale = false
        let resolved: URL
        do {
            resolved = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw HostError("The folder is no longer available. Choose it again in Settings.")
        }
        scoped = resolved.startAccessingSecurityScopedResource()
        url = resolved
        if stale, let fresh = try? resolved.bookmarkData() { DeviceSettings.folderBookmark = fresh }
        return try LocalFolder(resolved)
    }

    func require() throws -> LocalFolder {
        guard let folder = try current() else { throw HostError("Select the folder containing the database.") }
        return folder
    }

    /// A folder picked in Files. Returns true when it differs from the previous one.
    func choose(_ picked: URL) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let opened = picked.startAccessingSecurityScopedResource()
        do {
            _ = try LocalFolder(picked).list()
            let bookmark = try picked.bookmarkData()
            let previous = try? current()?.url
            let changed = previous?.standardizedFileURL != picked.standardizedFileURL
            release()
            DeviceSettings.folderBookmark = bookmark
            url = picked
            scoped = opened
            if changed { DeviceSettings.name = nil }
            return changed
        } catch {
            if opened { picked.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    func forget() {
        lock.lock()
        defer { lock.unlock() }
        release()
        DeviceSettings.folderBookmark = nil
        DeviceSettings.name = nil
    }

    #if DEBUG
    /// UI tests only: a folder inside the app's own container, which needs no bookmark.
    func useForTesting(_ folder: URL) {
        lock.lock()
        defer { lock.unlock() }
        release()
        url = folder
    }
    #endif

    private func release() {
        if scoped, let url { url.stopAccessingSecurityScopedResource() }
        scoped = false
        url = nil
    }
}
