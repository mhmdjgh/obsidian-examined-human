import Foundation
import UIKit
import WebKit

/// The page's requests (android/web/bridge.ts): JSON actions answered by id, and raw "chunk:" save parts.
/// File work runs on one serial queue, in the order the page sent it. The iOS counterpart of the action
/// switch in android/java/MainActivity.java: same actions, fields, replies and messages.
final class Bridge: NSObject {
    weak var controller: MainViewController?
    private let folders = FolderAccess.shared
    private let outbox: Outbox
    private let io = DispatchQueue(label: "org.examinedhuman.io", qos: .userInitiated)
    /// Bytes the page saves: filled in order by "chunk:" messages on the io queue.
    private var upload: Data?
    private var written = 0
    private var uploadFailed = false
    /// The Markdown note picked for import, kept for this session (its source is re-checked on save).
    private var note: URL?
    private var noteScoped = false
    private static let generic = "Could not access the selected files. Regrant folder access, check free space and retry."

    init(outbox: Outbox) {
        self.outbox = outbox
    }

    /// One message from the page (window.webkit.messageHandlers.eh), on the main thread.
    func receive(_ message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == WebAssets.scheme, origin.host == "localhost",
              let data = message.body as? String else { return }
        // Save chunks skip JSON: a database arrives as a few large Base64 strings, in order.
        if data.hasPrefix("chunk:") {
            io.async { self.append(data) }
            return
        }
        guard let bytes = data.data(using: .utf8), let msg = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              let id = Self.int(msg["id"]), let action = msg["action"] as? String else { return }
        handle(id, action, msg)
    }

    // MARK: Replies

    /// Omits `value` when nil (the page reads undefined); pass NSNull() for an explicit null.
    private func reply(_ id: Int, _ value: Any?, _ error: String?) {
        var out: [String: Any] = ["id": id]
        if let error { out["error"] = error } else if let value { out["value"] = value }
        send(out)
    }

    /// One streamed payload of a coach request, tagged with the page's stream number.
    private func event(_ stream: Int, _ data: String) {
        send(["stream": stream, "data": data])
    }

    private func send(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object), let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { self.controller?.post(json) }
    }

    private func submit(_ id: Int, _ job: @escaping () throws -> Any?) {
        io.async {
            do { self.reply(id, try job(), nil) } catch { self.reply(id, nil, Self.message(error)) }
        }
    }

    static func message(_ error: Error) -> String {
        if let host = error as? HostError, !host.message.isEmpty { return host.message }
        return generic
    }

    // MARK: Actions

    private func handle(_ id: Int, _ action: String, _ msg: [String: Any]) {
        switch action {
        case "folder", "note":
            guard let controller else { return reply(id, nil, "Selection cancelled.") }
            controller.pick(action) { result in
                switch result {
                case .failure(let error): self.reply(id, nil, Self.message(error))
                case .success(let url): self.submit(id) { try action == "folder" ? self.folderPicked(url) : self.notePicked(url) }
                }
            }
        case "lock":
            guard let controller else { return reply(id, nil, "Selection cancelled.") }
            controller.toggleLock { value, error in self.reply(id, value, error) }
        case "secure":
            // Opt-in: hide the app from screen recording and the app switcher. Off by default.
            DeviceSettings.secure.toggle()
            controller?.updateCover()
            reply(id, DeviceSettings.secure, nil)
        case "hide-names":
            // Opt-in: widgets and nudges show streaks without commitment names. Off by default.
            submit(id) {
                CoachStore.hideNames.toggle()
                Nudges.reschedule()
                CoachHost.refreshWidgets()
                return CoachStore.hideNames
            }
        case "appearance":
            controller?.setTheme(msg["theme"] as? String ?? "dark")
            reply(id, true, nil)
        case "coach-permission":
            Nudges.requestPermission { self.submit(id) { try CoachHost.handle("coach", msg) } }
        case "coach-launch":
            controller?.launchReady()
            submit(id) { try CoachHost.handle(action, msg) }
        case "coach", "coach-set", "coach-snapshot", "coach-test":
            submit(id) { try CoachHost.handle(action, msg) }
        // The coach's provider access. Keys stay native; see CoachAgent.
        case "agent-state":
            submit(id) { CoachAgent.state() }
        case "agent-key":
            askForKey(id, msg)
        case "agent-forget":
            submit(id) { try CoachAgent.forget(msg) }
        case "agent-send":
            CoachAgent.send(msg, event: { stream, payload in self.event(stream, payload) }, done: { value, error in self.reply(id, value, error) })
        case "agent-cancel":
            reply(id, CoachAgent.cancel(msg), nil)
        // Custom dashboards saved as Markdown: next to the database, or wherever the person picks.
        case "note-save":
            submit(id) { try self.saveNoteBesideDatabase(msg) }
        case "note-save-as":
            saveNoteAs(id, msg)
        default:
            submit(id) { try self.operate(action, msg) }
        }
    }

    private func askForKey(_ id: Int, _ msg: [String: Any]) {
        let target: String
        do { target = try CoachAgent.origin(msg["baseUrl"] as? String ?? "") } catch { return reply(id, nil, Self.message(error)) }
        let label = String((msg["label"] as? String ?? "").prefix(60))
        guard let controller else { return reply(id, nil, "Selection cancelled.") }
        controller.askForKey(label: label.trimmingCharacters(in: .whitespaces).isEmpty ? target : label,
                             host: String(target.dropFirst("https://".count))) { key in
            guard let key else { return self.reply(id, nil, "Selection cancelled.") }
            self.submit(id) { try CoachAgent.saveKey(key, for: target) }
        }
    }

    // MARK: Folder and files

    private func folderPicked(_ url: URL) throws -> Any {
        try LocalFolder.requireLocal(url)
        if try folders.choose(url) {
            outbox.clear()
            closeNote()
        }
        return try state()
    }

    private func notePicked(_ url: URL) throws -> Any {
        try LocalFolder.requireLocal(url)
        let opened = url.startAccessingSecurityScopedResource()
        guard url.pathExtension.lowercased() == "md" else {
            if opened { url.stopAccessingSecurityScopedResource() }
            throw HostError("Choose a Markdown (.md) note.")
        }
        closeNote()
        note = url
        noteScoped = opened
        let notePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        var path = "@ios/" + DatabaseFiles.hash(Data(notePath.utf8)).prefix(16) + "/" + url.lastPathComponent
        if let folder = try? folders.current() {
            let root = folder.url.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            if notePath.hasPrefix(root) { path = String(notePath.dropFirst(root.count)) }
        }
        let text = try readNote()
        return ["path": path, "length": text.count, "token": outbox.offer(text)] as [String: Any]
    }

    private func readNote() throws -> Data {
        guard let note else { throw HostError("Pick the Markdown note again.") }
        return try LocalFolder.readBounded(note, limit: 4 * 1024 * 1024)
    }

    private func closeNote() {
        if noteScoped, let note { note.stopAccessingSecurityScopedResource() }
        note = nil
        noteScoped = false
    }

    private func state() throws -> [String: Any] {
        var out: [String: Any] = ["lock": DeviceSettings.lock, "name": DeviceSettings.name ?? "", "secure": DeviceSettings.secure,
                                  "hideNames": CoachStore.hideNames]
        if let folder = try folders.current() {
            out["folder"] = folder.displayPath
            out["files"] = try folder.list().keys.filter { DatabaseFiles.validName($0) }.sorted()
        }
        return out
    }

    /// Runs on the io queue, in the order the page sent its chunks; `save` reports any failure.
    private func append(_ data: String) {
        guard upload != nil, !uploadFailed, let chunk = Data(base64Encoded: String(data.dropFirst(6))),
              written + chunk.count <= upload!.count else {
            uploadFailed = true
            return
        }
        upload!.replaceSubrange(written..<(written + chunk.count), with: chunk)
        written += chunk.count
    }

    private func operate(_ action: String, _ msg: [String: Any]) throws -> Any? {
        switch action {
        case "forget":
            folders.forget()
            outbox.clear()
            upload = nil
            closeNote()
            return try state()
        case "close":
            outbox.clear()
            upload = nil
            closeNote()
            return true
        case "state":
            return try state()
        default:
            break
        }
        let files = DatabaseFiles(try folders.require())
        let name = msg["name"] as? String ?? ""
        switch action {
        case "fingerprint":
            return try files.fingerprint(name)
        case "hash":
            return DatabaseFiles.hash(try files.read(name))
        case "open":
            let file = try files.load(name)
            return ["length": file.bytes.count, "stamp": file.stamp, "token": outbox.offer(file.bytes)] as [String: Any]
        case "remember":
            if name == DeviceSettings.name { return true }
            _ = try files.fingerprint(name)
            DeviceSettings.name = name
            return true
        case "part":
            return try outbox.part(Self.int(msg["offset"]) ?? -1)
        case "begin":
            let size = Self.int(msg["length"]) ?? 0
            guard size <= DatabaseFiles.limit, size >= 100 else { throw HostError("Invalid database size.") }
            upload = Data(count: size)
            written = 0
            uploadFailed = false
            return true
        case "save":
            let staged = upload
            upload = nil
            guard let bytes = staged, !uploadFailed, bytes.count == written else { throw HostError("Incomplete save.") }
            guard let expected = msg["expected"] as? String, let checksum = msg["checksum"] as? String else { throw HostError("Incomplete save.") }
            if !expected.isEmpty && name != (DeviceSettings.name ?? "") { throw HostError("Reopen the selected database.") }
            let noteHash = msg["noteHash"] as? String ?? ""
            let result = try files.save(name, expected: expected, stamp: msg["stamp"] as? String ?? "", bytes: bytes, checksum: checksum,
                                        daily: msg["dailyBackup"] as? Bool ?? false, keep: Self.int(msg["keep"]) ?? 0) {
                if !noteHash.isEmpty, try DatabaseFiles.hash(self.readNote()) != noteHash {
                    throw HostError("The Markdown source changed. Review it again.")
                }
            }
            closeNote()
            return ["backup": result.backup, "warning": result.warning, "stamp": result.stamp, "timings": result.timings] as [String: Any]
        default:
            throw HostError("Unknown host action.")
        }
    }

    // MARK: Notes saved from Custom dashboards

    /// A plain file name ending in .md: no folders, at most 100 characters before the extension.
    static func noteName(_ raw: String?) -> String {
        var name = (raw ?? "").replacingOccurrences(of: "[\\\\/:*?\"<>|\\x00-\\x1F\\x7F]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        name = DatabaseFiles.javaTrim(name)
        if name.lowercased().hasSuffix(".md") { name = DatabaseFiles.javaTrim(String(name.dropLast(3))) }
        if name.isEmpty || name == "." || name == ".." { name = "EH Dashboard" }
        if name.utf16.count > 100 { name = DatabaseFiles.javaTrim(String(name.utf16.prefix(100)) ?? String(name.prefix(100))) }
        return name + ".md"
    }

    private static func noteText(_ msg: [String: Any]) throws -> Data {
        guard let text = msg["text"] as? String else { throw HostError("Save the dashboard again.") }
        let data = Data(text.utf8)
        guard data.count <= 1024 * 1024 else { throw HostError("The note is too large to save.") }
        return data
    }

    /// Never replaces a file: a taken name gets " (2)", " (3)" and so on.
    private func saveNoteBesideDatabase(_ msg: [String: Any]) throws -> Any {
        let text = try Self.noteText(msg)
        let folder = try folders.require()
        let taken = Set(try folder.list().keys)
        var name = Self.noteName(msg["fileName"] as? String)
        let base = String(name.dropLast(3))
        var next = 2
        while taken.contains(name) {
            if next > 99 { throw HostError("Choose another file name.") }
            name = base + " (\(next)).md"
            next += 1
        }
        try LocalFolder.createNew(folder.child(name), text)
        return ["name": name, "folder": folder.displayPath]
    }

    private func saveNoteAs(_ id: Int, _ msg: [String: Any]) {
        let text: Data
        do { text = try Self.noteText(msg) } catch { return reply(id, nil, Self.message(error)) }
        let name = Self.noteName(msg["fileName"] as? String)
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = staging.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try text.write(to: file, options: .withoutOverwriting)
        } catch {
            return reply(id, nil, "Could not prepare the note. Check free space and retry.")
        }
        guard let controller else { return reply(id, nil, "Selection cancelled.") }
        controller.export(file) { result in
            try? FileManager.default.removeItem(at: staging)
            switch result {
            case .success(let saved): self.reply(id, ["name": saved.lastPathComponent], nil)
            case .failure(let error): self.reply(id, nil, Self.message(error))
            }
        }
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let double = number.doubleValue
            guard double.isFinite, abs(double) < 9e15 else { return nil }
            return Int(double.rounded(.towardZero))
        }
        if let text = value as? String { return Int(text) }
        return nil
    }
}
