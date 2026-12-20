import AppKit
import Foundation

enum MacOSActions {
    static func copyFileToPasteboard(url: URL) -> Bool {
        if Thread.isMainThread {
            return copyOnMain(url: url)
        }
        return DispatchQueue.main.sync {
            copyOnMain(url: url)
        }
    }

    static func revealInFinder(url: URL) {
        if Thread.isMainThread {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            DispatchQueue.main.sync {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private static func copyOnMain(url: URL) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([url as NSURL])
    }
}
