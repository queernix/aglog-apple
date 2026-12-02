import Foundation

/// Copy-to-pasteboard helper (FR-20 copyable example, FR-21 raw-JSON copy).
///
/// SwiftUI's `Pasteboard` environment value is not available in this SDK, so
/// this is the one AppKit/UIKit interop point — platform-guarded so the call
/// sites stay universal.
enum PasteboardWriter {
    static func copy(_ text: String) {
        #if canImport(AppKit)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
}

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
