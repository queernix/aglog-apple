#if os(macOS)
import AppKit

/// Settings > Launch executables-only selection predicate for the native
/// open panel: directories stay selectable (navigation must keep working),
/// files are selectable only when executable. `isExecutableFile(atPath:)`
/// follows symlinks, so a symlink to an executable stays selectable while a
/// symlink to a plain file is grayed out. Non-executable targets remain
/// reachable by typing the path directly into the field — the filter only
/// shapes the picker.
final class BinaryPickerExecutableFilter: NSObject, NSOpenSavePanelDelegate {
    static func isSelectable(_ url: URL) -> Bool {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return false
        }
        if isDirectory.boolValue {
            return true
        }
        return fileManager.isExecutableFile(atPath: url.path)
    }

    func panel(_ panel: Any, shouldEnable url: URL) -> Bool {
        Self.isSelectable(url)
    }
}
#endif
