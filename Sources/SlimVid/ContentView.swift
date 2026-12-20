import AppKit
import SlimVidCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var viewModel: QueueViewModel
    @ViewState private var isDropTargeted = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                headerBar
                Divider()

                if let banner = viewModel.banner {
                    bannerView(banner)
                }

                if let binaryError = viewModel.binaryError {
                    missingBinaryBanner(binaryError)
                }

                mainContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()
                footerBar
            }
            .background(Color(nsColor: .windowBackgroundColor))

            if isDropTargeted {
                dropOverlay
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    // MARK: - Header

    private enum PresetTab: String, CaseIterable, Identifiable {
        case balanced = "Баланс"
        case maxQuality = "Макс. качество"
        case webLightweight = "Суперлёгкое"
        case audioOnly = "Только звук"
        var id: String { rawValue }
    }

    private var selectedTabBinding: Binding<PresetTab> {
        Binding(
            get: {
                switch viewModel.selectedPreset {
                case .balanced: return .balanced
                case .maxQuality: return .maxQuality
                case .webLightweight: return .webLightweight
                case .audioMP3, .audioM4A: return .audioOnly
                }
            },
            set: { newTab in
                switch newTab {
                case .balanced: viewModel.selectedPreset = .balanced
                case .maxQuality: viewModel.selectedPreset = .maxQuality
                case .webLightweight: viewModel.selectedPreset = .webLightweight
                case .audioOnly:
                    if !viewModel.selectedPreset.isAudioOnly {
                        viewModel.selectedPreset = .audioMP3
                    }
                }
            }
        )
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Picker("Пресет", selection: selectedTabBinding) {
                    ForEach(PresetTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 440)

                Spacer(minLength: 8)

                ffmpegStatusPill
            }

            HStack(spacing: 8) {
                if viewModel.selectedPreset.isAudioOnly {
                    Picker("Формат звука", selection: $viewModel.selectedPreset) {
                        Text("MP3").tag(CompressionPreset.audioMP3)
                        Text("M4A").tag(CompressionPreset.audioM4A)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 112)
                }

                Text(viewModel.selectedPreset.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var ffmpegStatusPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(viewModel.binaries != nil ? Color.green : Color.red)
                .frame(width: 7, height: 7)

            Text(viewModel.ffmpegVersionLabel ?? (viewModel.binaries != nil ? "FFmpeg готов" : "Нет FFmpeg"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .help(viewModel.binaries?.ffmpegURL.path(percentEncoded: false) ?? "FFmpeg не найден")
    }

    // MARK: - Banners

    private func bannerView(_ banner: BannerMessage) -> some View {
        let accent: Color = {
            switch banner.kind {
            case .info: return .accentColor
            case .warning: return .orange
            case .error: return .red
            }
        }()
        let icon: String = {
            switch banner.kind {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }()

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(accent)
                .font(.system(size: 12))
            Text(banner.text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button {
                viewModel.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(accent.opacity(0.10))
    }

    private func missingBinaryBanner(_ error: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(error)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
            Spacer()
            Button("Проверить снова") {
                viewModel.detectBinaries()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.red.opacity(0.10))
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContent: some View {
        if viewModel.jobs.isEmpty {
            emptyDropZone
        } else {
            queueView
        }
    }

    private var emptyDropZone: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 84, height: 84)

                VStack(spacing: 6) {
                    Text("Перетащите видео сюда")
                        .font(.system(size: 18, weight: .semibold))

                    Text("MOV, MP4, M4V, MKV, WEBM · можно сразу несколько файлов")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }

                Button {
                    viewModel.openFilePicker()
                } label: {
                    Label("Выбрать файлы…", systemImage: "plus.circle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(viewModel.binaries == nil)

                Text("Также можно перетащить файлы прямо на иконку SlimVid в Dock")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(28)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(0.14),
                        style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
                    )
            )
            .padding(20)
        }
    }

    private var queueView: some View {
        VStack(spacing: 0) {
            // Compact add bar above queue
            HStack(spacing: 10) {
                Button {
                    viewModel.openFilePicker()
                } label: {
                    Label("Выбрать файлы…", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Text("или перетащите ещё видео в окно")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                Spacer()

                queueCounterText
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(viewModel.jobs) { job in
                        JobRowView(
                            job: job,
                            onCancel: { viewModel.cancelJob(job) },
                            onRetry: { viewModel.retryJob(job) },
                            onRemove: { viewModel.removeJob(job) },
                            onRevealInFinder: { url in viewModel.revealInFinder(url) },
                            onCopyFile: { url in viewModel.copyFileToPasteboard(job, url: url) }
                        )
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
        }
    }

    @ViewBuilder
    private var queueCounterText: some View {
        let active = viewModel.activeJobCount
        let total = viewModel.jobs.count
        let done = viewModel.completedJobsCount

        if active > 0 {
            Text("В работе: \(active) из \(total)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        } else if done > 0 {
            Text("Готово: \(done)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.green)
                .monospacedDigit()
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 14) {
                Toggle(isOn: $viewModel.autoCopyToClipboard) {
                    Text("Автокопировать в буфер (⌘V)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(viewModel.autoCopyToClipboard ? Color.primary : Color.secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Сразу копировать готовый файл в системный буфер обмена после сжатия.")

                Toggle(isOn: $viewModel.moveOriginalToTrash) {
                    Text("Оригинал в Корзину")
                        .font(.system(size: 11.5))
                        .foregroundStyle(viewModel.moveOriginalToTrash ? Color.orange : Color.secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Оригинал безопасно переносится в системную Корзину macOS (FileManager.trashItem) только после успешного создания готового MP4.")

                Spacer(minLength: 8)

                if viewModel.totalSavedBytes > 0 {
                    Text("Сэкономлено \(SlimVidFormatters.fileSize(viewModel.totalSavedBytes))")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.green)
                        .monospacedDigit()
                }

                if viewModel.activeJobCount > 1 {
                    Button("Отменить все") {
                        viewModel.cancelAllActive()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if viewModel.finishedJobsCount > 0 {
                    Button("Очистить") {
                        viewModel.clearFinished()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Убрать завершённые файлы из списка (⌘K)")
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: - Drop Overlay

    private var dropOverlay: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: 2.5, dash: [8, 6])
                )
                .padding(14)

            VStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text("Отпустите, чтобы добавить в очередь")
                    .font(.system(size: 16, weight: .semibold))
                Text(
                    viewModel.selectedPreset.isAudioOnly
                        ? "Режим: \(viewModel.selectedPreset.title) · 192 kbps"
                        : "Пресет: \(viewModel.selectedPreset.title) · CRF \(viewModel.selectedPreset.crf)"
                )
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            )
        }
        .allowsHitTesting(false)
    }

    // MARK: - Drop Handling

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }

        Task { @MainActor in
            let urls = await DropURLCollector.extractFileURLs(from: fileProviders)
            if !urls.isEmpty {
                viewModel.enqueue(urls: urls)
            }
        }
        return true
    }
}

/// Safely extracts local file URLs from NSItemProvider drops, preserving Cyrillic, spaces,
/// non-breaking spaces (\u00a0), and resolving macOS file-reference URLs (`/.file/id=...`).
@MainActor
private enum DropURLCollector {
    static func extractFileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var collected: [URL] = []
        for provider in providers {
            if let url = await loadFileURL(from: provider) {
                collected.append(url)
            }
        }
        return collected
    }

    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var resolvedURL: URL?

                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else if let nsurl = item as? NSURL {
                    resolvedURL = nsurl as URL
                } else if let str = item as? String {
                    resolvedURL = URL(string: str)
                }

                if let url = resolvedURL {
                    // Convert macOS file-reference URLs (/.file/id=...) to real POSIX file path URLs.
                    let filePathURL = (url as NSURL).filePathURL ?? url
                    continuation.resume(returning: filePathURL.standardizedFileURL)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
