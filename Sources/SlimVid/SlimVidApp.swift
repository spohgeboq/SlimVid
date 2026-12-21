import AppKit
import SlimVidCore
import SwiftUI

/// Refers directly to SwiftUI's `State<Value>` property wrapper struct so builds work cleanly
/// with Apple Command Line Tools (which omit the Xcode-only `SwiftUIMacros` compiler plugin).
typealias ViewState<Value> = SwiftUI.State<Value>

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindowAction: (() -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationService.shared.configure()
        NSApp.setActivationPolicy(.regular)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc(compressVideos:userData:error:)
    func compressVideos(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractFileURLs(from: pboard)
        guard !urls.isEmpty else { return }
        QueueViewModel.shared.enqueue(urls: urls)
        bringMainWindowToFront()
    }

    @objc(upscaleImages:userData:error:)
    func upscaleImages(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractFileURLs(from: pboard)
        guard !urls.isEmpty else { return }
        let vm = QueueViewModel.shared
        let chosenPreset: ImageActionPreset = vm.selectedImagePreset.isUpscale ? vm.selectedImagePreset : .upscale2x
        vm.enqueue(urls: urls, imagePresetOverride: chosenPreset)
        bringMainWindowToFront()
    }

    @objc(removeImageBackground:userData:error:)
    func removeImageBackground(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractFileURLs(from: pboard)
        guard !urls.isEmpty else { return }
        QueueViewModel.shared.enqueue(urls: urls, imagePresetOverride: .removeBackground)
        bringMainWindowToFront()
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        QueueViewModel.shared.enqueue(urls: urls)
        bringMainWindowToFront()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            bringMainWindowToFront()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        QueueViewModel.shared.shutdown()
    }

    private func extractFileURLs(from pboard: NSPasteboard) -> [URL] {
        (pboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []
    }

    private func bringMainWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        openMainWindowAction?()
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

@main
struct SlimVidApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @ViewState private var viewModel = QueueViewModel.shared

    var body: some Scene {
        Window("SlimVid", id: "main") {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 560, minHeight: 520)
                .onAppear {
                    appDelegate.openMainWindowAction = { [openWindow] in
                        openWindow(id: "main")
                    }
                }
        }
        .defaultSize(width: 660, height: 700)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Выбрать файлы…") {
                    viewModel.openFilePicker()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Скопировать") {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c", modifiers: .command)

                Button("Вставить фото из буфера") {
                    viewModel.pasteFromClipboard()
                }
                .keyboardShortcut("v", modifiers: .command)
            }

            CommandMenu("Режим и пресеты") {
                Button("Режим: Видео") {
                    viewModel.activeMode = .video
                }
                Button("Режим: Фото (AI)") {
                    viewModel.activeMode = .image
                }

                Divider()

                if viewModel.activeMode == .image {
                    Button("Апскейл 2× (AI)") {
                        viewModel.selectedImagePreset = .upscale2x
                    }
                    .keyboardShortcut("1", modifiers: .command)

                    Button("Апскейл 4× (AI)") {
                        viewModel.selectedImagePreset = .upscale4x
                    }
                    .keyboardShortcut("2", modifiers: .command)

                    Button("Удалить фон (PNG)") {
                        viewModel.selectedImagePreset = .removeBackground
                    }
                    .keyboardShortcut("3", modifiers: .command)

                    Button("Сжать фото") {
                        viewModel.selectedImagePreset = .compressImage
                    }
                    .keyboardShortcut("4", modifiers: .command)
                } else {
                    Button("Баланс (CRF 24)") {
                        viewModel.selectedPreset = .balanced
                    }
                    .keyboardShortcut("1", modifiers: .command)

                    Button("Макс. качество (CRF 20)") {
                        viewModel.selectedPreset = .maxQuality
                    }
                    .keyboardShortcut("2", modifiers: .command)

                    Button("Суперлёгкое (Web / Telegram)") {
                        viewModel.selectedPreset = .webLightweight
                    }
                    .keyboardShortcut("3", modifiers: .command)

                    Button("Только звук (MP3)") {
                        viewModel.selectedPreset = .audioMP3
                    }
                    .keyboardShortcut("4", modifiers: .command)

                    Button("Только звук (M4A)") {
                        viewModel.selectedPreset = .audioM4A
                    }
                    .keyboardShortcut("5", modifiers: .command)
                }

                Divider()

                Button("Очистить завершённые") {
                    viewModel.clearFinished()
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(viewModel.finishedJobsCount == 0)
            }
        }
    }
}
