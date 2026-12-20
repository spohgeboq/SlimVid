import AppKit
import Foundation
import UniformTypeIdentifiers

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

    /// Opens native macOS Finder file picker safely above Chrome (ideal when called from a Chrome toolbar popup).
    static func pickLocalVideoFiles() -> [URL] {
        let runOnMain: () -> [URL] = {
            MainActor.assumeIsolated {
                let prevPolicy = NSApp.activationPolicy()
                NSApp.setActivationPolicy(.accessory)
                NSApp.activate(ignoringOtherApps: true)

                let panel = NSOpenPanel()
                panel.title = "Выберите видео для сжатия (SlimVid)"
                panel.prompt = "Сжать"
                panel.allowsMultipleSelection = true
                panel.canChooseDirectories = false
                panel.canChooseFiles = true
                panel.level = .floating

                var types: [UTType] = [.movie, .quickTimeMovie, .mpeg4Movie]
                for ext in ["m4v", "mkv", "webm"] {
                    if let uti = UTType(filenameExtension: ext) {
                        types.append(uti)
                    }
                }
                panel.allowedContentTypes = types

                let response = panel.runModal()
                let urls = (response == .OK) ? panel.urls : []

                NSApp.setActivationPolicy(prevPolicy)
                return urls
            }
        }

        if Thread.isMainThread {
            return runOnMain()
        }
        return DispatchQueue.main.sync {
            runOnMain()
        }
    }

    private static func copyOnMain(url: URL) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([url as NSURL])
    }
}
