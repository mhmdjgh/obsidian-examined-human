#if DEBUG
import Foundation

/// UI tests only (Debug builds): start from a known state and a copy of the demo database.
/// EH_TEST_RESET=1 clears this app's settings and web storage; EH_TEST_DATABASE=<path> copies that file
/// into Documents/EH/EH.db and selects it, as if the person had picked that folder in Files.
enum TestHooks {
    static var resetWebData = false

    static func prepare() {
        let environment = ProcessInfo.processInfo.environment
        if environment["EH_TEST_RESET"] == "1" {
            resetWebData = true
            let standard = UserDefaults.standard
            for key in standard.dictionaryRepresentation().keys where key.hasPrefix("device.") || key.hasPrefix("nudges.") {
                standard.removeObject(forKey: key)
            }
            for key in AppGroup.defaults.dictionaryRepresentation().keys where key.hasPrefix("coach.") {
                AppGroup.defaults.removeObject(forKey: key)
            }
        }
        guard let source = environment["EH_TEST_DATABASE"], !source.isEmpty,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = documents.appendingPathComponent("EH", isDirectory: true)
        let files = FileManager.default
        try? files.removeItem(at: folder)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.copyItem(at: URL(fileURLWithPath: source), to: folder.appendingPathComponent("EH.db"))
        } catch {
            NSLog("EH test database not copied: %@", error.localizedDescription)
            return
        }
        FolderAccess.shared.useForTesting(folder)
        DeviceSettings.name = "EH.db"
    }
}
#endif
