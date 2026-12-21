import AppKit
import Foundation
import SlimVidCore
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
    static func pickLocalFiles(mode: String = "video") -> [URL] {
        let isImageMode = (mode == "image")
        let runOnMain: () -> [URL] = {
            MainActor.assumeIsolated {
                let prevPolicy = NSApp.activationPolicy()
                NSApp.setActivationPolicy(.accessory)
                NSApp.activate(ignoringOtherApps: true)

                let panel = NSOpenPanel()
                panel.title = isImageMode ? "Выберите фото для обработки (SlimVid)" : "Выберите видео для сжатия (SlimVid)"
                panel.prompt = isImageMode ? "Обработать" : "Сжать"
                panel.allowsMultipleSelection = true
                panel.canChooseDirectories = false
                panel.canChooseFiles = true
                panel.level = .floating

                if isImageMode {
                    var types: [UTType] = [.image, .png, .jpeg, .heic, .tiff, .bmp]
                    for ext in ["webp", "heif", "avif"] {
                        if let uti = UTType(filenameExtension: ext) {
                            types.append(uti)
                        }
                    }
                    panel.allowedContentTypes = types
                } else {
                    var types: [UTType] = [.movie, .quickTimeMovie, .mpeg4Movie]
                    for ext in ["m4v", "mkv", "webm"] {
                        if let uti = UTType(filenameExtension: ext) {
                            types.append(uti)
                        }
                    }
                    panel.allowedContentTypes = types
                }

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

        // For images, put BOTH fileURL (for Finder / Telegram Desktop / Slack) AND PNG data
        // (for Chrome web apps like Telegram Web, Notion Web, ChatGPT, Figma) on a single pasteboard item!
        if SupportedImageFormats.isSupported(url: url) {
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)

            let size = ImageInspector.fileSizeBytes(at: url)
            if size > 0 && size <= 45 * 1024 * 1024 {
                if url.pathExtension.lowercased() == "png", let raw = try? Data(contentsOf: url) {
                    item.setData(raw, forType: .png)
                } else if let cgImage = try? ImageInspector.loadOrientedCGImage(from: url) {
                    let rep = NSBitmapImageRep(cgImage: cgImage)
                    if let pngData = rep.representation(using: .png, properties: [:]) {
                        item.setData(pngData, forType: .png)
                    }
                }
            }
            if pasteboard.writeObjects([item]) {
                return true
            }
        }

        return pasteboard.writeObjects([url as NSURL])
    }
}
