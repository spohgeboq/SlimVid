import AppKit
import Foundation
import Observation
import SlimVidCore
import SlimVidHUD
import UniformTypeIdentifiers

enum AppMode: String, CaseIterable, Identifiable {
    case video = "Видео"
    case image = "Фото"
    var id: String { rawValue }
}

enum JobState: Equatable {
    case queued
    case probing
    case compressing(ProgressUpdate)
    case processingImage(ImageProgressUpdate)
    case completed(CompressionResult)
    case completedImage(ImageProcessResult)
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .queued, .probing, .compressing, .processingImage:
            return true
        case .completed, .completedImage, .cancelled, .failed:
            return false
        }
    }

    var isFinished: Bool {
        !isActive
    }
}

@MainActor
@Observable
final class VideoJob: Identifiable {
    let id: UUID
    let inputURL: URL
    let fileName: String
    let isImage: Bool
    let deleteInputAfterCompletion: Bool
    let outputDirectoryOverride: URL?
    var preset: CompressionPreset
    var imagePreset: ImageActionPreset
    var imageModel: UpscaleModel
    var state: JobState
    var metadata: VideoMetadata?
    var imageMetadata: ImageMetadata?
    var thumbnail: NSImage?
    var justCopied: Bool = false
    var autoCopied: Bool = false

    var task: Task<Void, Never>?

    init(
        inputURL: URL,
        preset: CompressionPreset,
        isImage: Bool = false,
        imagePreset: ImageActionPreset = .upscale2x,
        imageModel: UpscaleModel = .photo,
        deleteInputAfterCompletion: Bool = false,
        outputDirectoryOverride: URL? = nil
    ) {
        self.id = UUID()
        self.inputURL = inputURL
        self.fileName = inputURL.lastPathComponent
        self.isImage = isImage
        self.preset = preset
        self.imagePreset = imagePreset
        self.imageModel = imageModel
        self.deleteInputAfterCompletion = deleteInputAfterCompletion
        self.outputDirectoryOverride = outputDirectoryOverride
        self.state = .queued
    }

    var shortBadge: String {
        isImage ? imagePreset.shortBadge : preset.shortBadge
    }
}

struct BannerMessage: Identifiable, Equatable {
    enum Kind: Equatable {
        case info
        case warning
        case error
    }

    let id = UUID()
    let kind: Kind
    let text: String
}

@MainActor
@Observable
final class QueueViewModel {
    static let shared = QueueViewModel()

    var activeMode: AppMode = .video
    var selectedPreset: CompressionPreset = .balanced
    var selectedImagePreset: ImageActionPreset = .upscale2x
    var selectedUpscaleModel: UpscaleModel = .photo
    var moveOriginalToTrash: Bool = false
    var autoCopyToClipboard: Bool {
        didSet {
            UserDefaults.standard.set(autoCopyToClipboard, forKey: "SlimVid.autoCopyToClipboard")
        }
    }
    var maxConcurrentJobs: Int = 2
    var jobs: [VideoJob] = []
    var binaries: FFmpegBinaries?
    var ffmpegVersionLabel: String?
    var binaryError: String?
    var upscaler: UpscalerInstallation?
    var upscalerError: String?
    var banner: BannerMessage?

    private let runner = CompressionRunner()
    private let imageRunner = ImageProcessorRunner()
    private var runningJobIDs: Set<UUID> = []

    // Batch tracking for FloatingPillHUD & multi-file auto-copy.
    private var batchActive = false
    private var batchCompletedCount = 0
    private var batchFailedCount = 0
    private var batchOriginalBytes: Int64 = 0
    private var batchCompressedBytes: Int64 = 0
    private var batchLastCompletedName: String?
    private var batchLastImageResult: ImageProcessResult?
    private var batchCompletedOutputURLs: [URL] = []
    private var bannerDismissTask: Task<Void, Never>?

    private init() {
        if UserDefaults.standard.object(forKey: "SlimVid.autoCopyToClipboard") == nil {
            self.autoCopyToClipboard = true
        } else {
            self.autoCopyToClipboard = UserDefaults.standard.bool(forKey: "SlimVid.autoCopyToClipboard")
        }
        detectBinaries()
    }

    var activeJobCount: Int {
        jobs.filter { $0.state.isActive }.count
    }

    var completedJobsCount: Int {
        jobs.filter {
            switch $0.state {
            case .completed, .completedImage: return true
            default: return false
            }
        }.count
    }

    var finishedJobsCount: Int {
        jobs.filter { $0.state.isFinished }.count
    }

    var totalSavedBytes: Int64 {
        jobs.reduce(0) { sum, job in
            switch job.state {
            case .completed(let res):
                return sum + max(0, res.savedBytes)
            case .completedImage(let res) where res.preset == .compressImage:
                return sum + max(0, res.savedBytes)
            default:
                return sum
            }
        }
    }

    func detectBinaries() {
        do {
            let located = try FFmpegLocator.locate()
            self.binaries = located
            self.binaryError = nil
            Task {
                let version = await FFmpegLocator.readVersionSummary(for: located)
                self.ffmpegVersionLabel = version
            }
        } catch {
            self.binaries = nil
            self.ffmpegVersionLabel = nil
            self.binaryError = error.localizedDescription
        }

        do {
            self.upscaler = try ImageUpscalerLocator.locate()
            self.upscalerError = nil
        } catch {
            self.upscaler = nil
            self.upscalerError = error.localizedDescription
        }
    }

    func enqueue(
        urls: [URL],
        imagePresetOverride: ImageActionPreset? = nil,
        imageModelOverride: UpscaleModel? = nil
    ) {
        guard !urls.isEmpty else { return }

        let (videoURLs, imageURLs, skippedCount) = expandAndFilter(urls: urls)

        if videoURLs.isEmpty && imageURLs.isEmpty {
            if skippedCount > 0 {
                showBanner(
                    .warning,
                    text: "Поддерживаются видео (.mov, .mp4, .m4v, .mkv, .webm) и фото (.png, .jpg, .webp, .heic)."
                )
            }
            return
        }

        // Auto-switch UI mode to match dropped content cleanly.
        if !imageURLs.isEmpty && videoURLs.isEmpty {
            activeMode = .image
            if let override = imagePresetOverride {
                selectedImagePreset = override
            }
        } else if !videoURLs.isEmpty && imageURLs.isEmpty {
            activeMode = .video
        }

        if !videoURLs.isEmpty && binaries == nil {
            detectBinaries()
            if binaries == nil {
                showBanner(
                    .error,
                    text: binaryError ?? "FFmpeg не найден. Установите через Homebrew: brew install ffmpeg-full"
                )
            }
        }

        let effImagePreset = imagePresetOverride ?? selectedImagePreset
        let effImageModel = imageModelOverride ?? selectedUpscaleModel
        if !imageURLs.isEmpty && effImagePreset.isUpscale && upscaler == nil {
            detectBinaries()
            if upscaler == nil {
                showBanner(
                    .error,
                    text: upscalerError ?? "AI-апскейлер не установлен. Запустите ./scripts/build_app.sh"
                )
            }
        }

        NotificationService.shared.requestAuthorizationIfNeeded()

        var addedCount = 0
        var duplicateCount = 0
        let activePaths = Set(
            jobs
                .filter { $0.state.isActive }
                .map { $0.inputURL.standardizedFileURL.path }
        )
        var seenInDrop = Set<String>()

        if binaries != nil {
            for url in videoURLs {
                let stdPath = url.standardizedFileURL.path
                if activePaths.contains(stdPath) || seenInDrop.contains(stdPath) {
                    duplicateCount += 1
                    continue
                }
                seenInDrop.insert(stdPath)

                let job = VideoJob(inputURL: url, preset: selectedPreset, isImage: false)
                jobs.append(job)
                addedCount += 1

                Task {
                    let thumb = await ThumbnailService.generateThumbnail(for: url)
                    job.thumbnail = thumb
                }
            }
        }

        if !effImagePreset.isUpscale || upscaler != nil {
            for url in imageURLs {
                let stdPath = url.standardizedFileURL.path
                if activePaths.contains(stdPath) || seenInDrop.contains(stdPath) {
                    duplicateCount += 1
                    continue
                }
                seenInDrop.insert(stdPath)

                let job = VideoJob(
                    inputURL: url,
                    preset: selectedPreset,
                    isImage: true,
                    imagePreset: effImagePreset,
                    imageModel: effImageModel
                )
                jobs.append(job)
                addedCount += 1

                Task {
                    let thumb = await ThumbnailService.generateThumbnail(for: url)
                    job.thumbnail = thumb
                }
            }
        }

        if addedCount > 0 && !batchActive {
            resetBatchStats()
            batchActive = true
        }

        if skippedCount > 0 && duplicateCount > 0 {
            showBanner(.info, text: "Добавлено: \(addedCount). Пропущено неподдерживаемых: \(skippedCount), дубликатов: \(duplicateCount).")
        } else if skippedCount > 0 {
            showBanner(.info, text: "Добавлено файлов: \(addedCount). Пропущено неподдерживаемых: \(skippedCount).")
        } else if duplicateCount > 0 && addedCount == 0 {
            showBanner(.info, text: "Эти файлы уже находятся в очереди.")
        }

        scheduleNextJobs()
    }

    func pasteFromClipboard() {
        let pb = NSPasteboard.general

        // 1) If clipboard contains file URLs of supported images or videos, enqueue them directly.
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let valid = urls.filter { SupportedMediaFormats.isSupported(url: $0) }
            if !valid.isEmpty {
                enqueue(urls: valid)
                return
            }
        }

        // 2) Otherwise check raw bitmap/image data (e.g. screenshot via Cmd+Ctrl+Shift+4 or Copy Image from Chrome).
        guard let imageData = pb.data(forType: .png)
            ?? pb.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) else {
            showBanner(.warning, text: "В буфере обмена нет картинки или файла. Скопируйте фото и нажмите ⌘V.")
            return
        }

        if selectedImagePreset.isUpscale && upscaler == nil {
            detectBinaries()
            if upscaler == nil {
                showBanner(.error, text: upscalerError ?? "AI-апскейлер не установлен.")
                return
            }
        }

        let fm = FileManager.default
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = formatter.string(from: Date())
        let tempURL = fm.temporaryDirectory.appendingPathComponent("Скриншот_\(stamp).png")

        do {
            try imageData.write(to: tempURL, options: .atomic)
        } catch {
            showBanner(.error, text: "Не удалось сохранить изображение из буфера: \(error.localizedDescription)")
            return
        }

        activeMode = .image
        let job = VideoJob(
            inputURL: tempURL,
            preset: selectedPreset,
            isImage: true,
            imagePreset: selectedImagePreset,
            imageModel: selectedUpscaleModel,
            deleteInputAfterCompletion: false, // Keep temp intact for Before/After comparison until removed/quit
            outputDirectoryOverride: downloads
        )
        jobs.append(job)

        Task {
            let thumb = await ThumbnailService.generateThumbnail(for: tempURL)
            job.thumbnail = thumb
        }

        if !batchActive {
            resetBatchStats()
            batchActive = true
        }
        scheduleNextJobs()
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.title = activeMode == .image ? "Выберите фото для обработки" : "Выберите видео для сжатия"
        panel.prompt = activeMode == .image ? "Обработать" : "Сжать"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = allowedOpenPanelTypes(for: activeMode)

        if panel.runModal() == .OK {
            enqueue(urls: panel.urls)
        }
    }

    func cancelJob(_ job: VideoJob) {
        switch job.state {
        case .queued:
            job.state = .cancelled
            checkBatchCompletion()
        case .probing, .compressing, .processingImage:
            job.state = .cancelled
            runner.cancel(jobID: job.id)
            imageRunner.cancel(jobID: job.id)
            job.task?.cancel()
            runningJobIDs.remove(job.id)
            scheduleNextJobs()
            checkBatchCompletion()
        case .completed, .completedImage, .cancelled, .failed:
            break
        }
    }

    func cancelAllActive() {
        for job in jobs where job.state.isActive {
            job.state = .cancelled
            runner.cancel(jobID: job.id)
            imageRunner.cancel(jobID: job.id)
            job.task?.cancel()
        }
        runningJobIDs.removeAll()
        batchActive = false
    }

    func retryJob(_ job: VideoJob) {
        guard !job.state.isActive else { return }
        if job.isImage {
            if selectedImagePreset.isUpscale && upscaler == nil {
                detectBinaries()
            }
            if selectedImagePreset.isUpscale && upscaler == nil {
                showBanner(.error, text: upscalerError ?? "AI-апскейлер не найден.")
                return
            }
            job.imagePreset = selectedImagePreset
            job.imageModel = selectedUpscaleModel
        } else {
            if binaries == nil {
                detectBinaries()
            }
            guard binaries != nil else {
                showBanner(.error, text: binaryError ?? "FFmpeg не найден.")
                return
            }
            job.preset = selectedPreset
        }

        job.state = .queued

        if !batchActive {
            resetBatchStats()
            batchActive = true
        }
        scheduleNextJobs()
    }

    func removeJob(_ job: VideoJob) {
        if job.state.isActive {
            cancelJob(job)
        }
        cleanupTempClipboardInput(for: job)
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() {
        for job in jobs where job.state.isFinished {
            cleanupTempClipboardInput(for: job)
        }
        jobs.removeAll { $0.state.isFinished }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copyFileToPasteboard(_ job: VideoJob?, url: URL) {
        Self.writeToPasteboard(url: url)

        if let job {
            job.justCopied = true
            Task {
                try? await Task.sleep(for: .seconds(1.8))
                job.justCopied = false
            }
        }
    }

    func dismissBanner() {
        bannerDismissTask?.cancel()
        banner = nil
    }

    func shutdown() {
        for job in jobs {
            job.task?.cancel()
            cleanupTempClipboardInput(for: job)
        }
        runner.cancelAll(waitBriefly: true)
        imageRunner.cancelAll(waitBriefly: true)
    }

    // MARK: - Scheduling

    private func scheduleNextJobs() {
        while runningJobIDs.count < maxConcurrentJobs {
            guard let nextJob = jobs.first(where: { job in
                guard job.state == .queued else { return false }
                if job.isImage {
                    return !job.imagePreset.isUpscale || upscaler != nil
                }
                return binaries != nil
            }) else {
                break
            }
            if nextJob.isImage {
                startImage(job: nextJob)
            } else if let binaries {
                startVideo(job: nextJob, binaries: binaries)
            }
        }
    }

    private func startImage(job: VideoJob) {
        runningJobIDs.insert(job.id)
        job.state = .processingImage(ImageProgressUpdate(fraction: 0.05, statusText: "Подготовка…"))

        let jobID = job.id
        let inputURL = job.inputURL
        let preset = job.imagePreset
        let model = job.imageModel
        let upscaler = self.upscaler
        let ffmpegURL = self.binaries?.ffmpegURL
        let shouldTrashOriginal = moveOriginalToTrash && job.outputDirectoryOverride == nil
        let outputDir = job.outputDirectoryOverride
        let imageRunner = self.imageRunner

        job.task = Task { [weak self] in
            guard let self else { return }
            do {
                let meta = try ImageInspector.inspect(url: inputURL)
                if Task.isCancelled || job.state == .cancelled {
                    self.finishJob(jobID: jobID, state: .cancelled)
                    return
                }
                job.imageMetadata = meta

                let result = try await imageRunner.process(
                    jobID: jobID,
                    inputURL: inputURL,
                    metadata: meta,
                    preset: preset,
                    model: model,
                    upscaler: upscaler,
                    ffmpegURL: ffmpegURL,
                    moveOriginalToTrash: shouldTrashOriginal,
                    outputDirectory: outputDir
                ) { update in
                    Task { @MainActor in
                        if case .processingImage = job.state {
                            job.state = .processingImage(update)
                        }
                    }
                }

                self.batchCompletedCount += 1
                self.batchOriginalBytes += result.originalSizeBytes
                self.batchCompressedBytes += result.outputSizeBytes
                self.batchLastCompletedName = result.outputURL.lastPathComponent
                self.batchLastImageResult = result
                self.batchCompletedOutputURLs.append(result.outputURL)

                if self.autoCopyToClipboard {
                    Self.writeToPasteboard(url: result.outputURL)
                    job.autoCopied = true
                }

                // Update thumbnail to reflect transparent PNG or processed result!
                Task {
                    if let updatedThumb = await ThumbnailService.generateThumbnail(for: result.outputURL) {
                        job.thumbnail = updatedThumb
                    }
                }

                self.finishJob(jobID: jobID, state: .completedImage(result))
            } catch SlimVidImageError.cancelled {
                self.finishJob(jobID: jobID, state: .cancelled)
            } catch is CancellationError {
                self.finishJob(jobID: jobID, state: .cancelled)
            } catch {
                self.batchFailedCount += 1
                self.finishJob(jobID: jobID, state: .failed(error.localizedDescription))
            }
        }
    }

    private func startVideo(job: VideoJob, binaries: FFmpegBinaries) {
        runningJobIDs.insert(job.id)
        job.state = .probing

        let jobID = job.id
        let inputURL = job.inputURL
        let preset = job.preset
        let shouldTrashOriginal = moveOriginalToTrash
        let runner = self.runner

        job.task = Task { [weak self] in
            guard let self else { return }
            do {
                let metadata = try await FFprobeService.probe(url: inputURL, ffprobeURL: binaries.ffprobeURL)
                if Task.isCancelled || job.state == .cancelled {
                    self.finishJob(jobID: jobID, state: .cancelled)
                    return
                }

                job.metadata = metadata
                job.state = .compressing(
                    ProgressUpdate(fraction: 0, outTimeSeconds: 0, speed: nil, etaSeconds: nil)
                )

                let result = try await runner.compress(
                    jobID: jobID,
                    inputURL: inputURL,
                    metadata: metadata,
                    preset: preset,
                    binaries: binaries,
                    moveOriginalToTrash: shouldTrashOriginal
                ) { update in
                    Task { @MainActor in
                        if case .compressing = job.state {
                            job.state = .compressing(update)
                        }
                    }
                }

                self.batchCompletedCount += 1
                self.batchOriginalBytes += result.originalSizeBytes
                self.batchCompressedBytes += result.compressedSizeBytes
                self.batchLastCompletedName = result.outputURL.lastPathComponent
                self.batchLastImageResult = nil
                self.batchCompletedOutputURLs.append(result.outputURL)

                if self.autoCopyToClipboard {
                    Self.writeToPasteboard(url: result.outputURL)
                    job.autoCopied = true
                }

                self.finishJob(jobID: jobID, state: .completed(result))
            } catch SlimVidError.cancelled {
                self.finishJob(jobID: jobID, state: .cancelled)
            } catch is CancellationError {
                self.finishJob(jobID: jobID, state: .cancelled)
            } catch {
                self.batchFailedCount += 1
                self.finishJob(jobID: jobID, state: .failed(error.localizedDescription))
            }
        }
    }

    private func finishJob(jobID: UUID, state: JobState) {
        runningJobIDs.remove(jobID)
        if let job = jobs.first(where: { $0.id == jobID }) {
            if job.state != .cancelled || state == .cancelled {
                job.state = state
            }
            job.task = nil
        }
        scheduleNextJobs()
        checkBatchCompletion()
    }

    private func checkBatchCompletion() {
        guard batchActive else { return }
        let stillActive = jobs.contains { $0.state.isActive }
        guard !stillActive else { return }

        batchActive = false
        if autoCopyToClipboard && batchCompletedOutputURLs.count > 1 {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(batchCompletedOutputURLs.map { $0 as NSURL })
        }

        if batchCompletedCount > 0 {
            if batchCompletedCount == 1, let imgRes = batchLastImageResult {
                FloatingPillHUD.shared.show(
                    FloatingPillPayload(
                        headline: imgRes.formattedHeadline,
                        badgeText: imgRes.formattedChangeBadge,
                        badgeIsPositive: imgRes.badgeIsPositive,
                        subtitle: imgRes.outputURL.lastPathComponent,
                        copiedToClipboard: autoCopyToClipboard,
                        fileURLs: [imgRes.outputURL]
                    )
                )
                return
            }

            let fromStr = SlimVidFormatters.fileSize(batchOriginalBytes)
            let toStr = SlimVidFormatters.fileSize(batchCompressedBytes)
            let pct: Int = {
                guard batchOriginalBytes > 0 else { return 0 }
                let ratio = Double(batchOriginalBytes - batchCompressedBytes) / Double(batchOriginalBytes)
                return Int((ratio * 100.0).rounded())
            }()
            let changeBadge: String = {
                let raw = pct > 0 ? "−\(pct)%" : (pct < 0 ? "+\(abs(pct))%" : "0%")
                if batchCompletedCount == 1,
                   let lastAudio = jobs.last(where: { if case .completed = $0.state { return $0.preset.isAudioOnly } else { return false } }) {
                    return "\(lastAudio.preset.shortBadge) \(raw)"
                }
                return raw
            }()

            let headline: String
            let subtitle: String
            if batchCompletedCount == 1 {
                headline = "\(fromStr) → \(toStr)"
                subtitle = batchLastCompletedName ?? "Готово"
            } else {
                let saved = max(0, batchOriginalBytes - batchCompressedBytes)
                headline = "Готово файлов: \(batchCompletedCount)"
                subtitle = saved > 0 ? "Сэкономлено \(SlimVidFormatters.fileSize(saved))" : "Очередь завершена"
            }

            FloatingPillHUD.shared.show(
                FloatingPillPayload(
                    headline: headline,
                    badgeText: batchCompletedCount == 1 ? changeBadge : "\(batchCompletedCount)",
                    badgeIsPositive: batchCompletedCount > 1 || pct > 0,
                    subtitle: subtitle,
                    copiedToClipboard: autoCopyToClipboard,
                    fileURLs: batchCompletedOutputURLs
                )
            )
        }
    }

    private func resetBatchStats() {
        batchCompletedCount = 0
        batchFailedCount = 0
        batchOriginalBytes = 0
        batchCompressedBytes = 0
        batchLastCompletedName = nil
        batchLastImageResult = nil
        batchCompletedOutputURLs.removeAll()
    }

    private func showBanner(_ kind: BannerMessage.Kind, text: String) {
        bannerDismissTask?.cancel()
        banner = BannerMessage(kind: kind, text: text)
        if kind != .error {
            bannerDismissTask = Task {
                try? await Task.sleep(for: .seconds(4.5))
                if !Task.isCancelled {
                    self.banner = nil
                }
            }
        }
    }

    private func cleanupTempClipboardInput(for job: VideoJob) {
        let tmpDir = FileManager.default.temporaryDirectory.standardizedFileURL.path
        if job.inputURL.standardizedFileURL.path.hasPrefix(tmpDir) {
            try? FileManager.default.removeItem(at: job.inputURL)
        }
    }

    private static func writeToPasteboard(url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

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
                return
            }
        }

        pasteboard.writeObjects([url as NSURL])
    }

    // MARK: - File Expansion & Filtering

    private func expandAndFilter(urls: [URL]) -> (videos: [URL], images: [URL], skippedCount: Int) {
        var videos: [URL] = []
        var images: [URL] = []
        var skipped = 0
        let fm = FileManager.default

        for url in urls where url.isFileURL {
            var isDir: ObjCBool = false
            let path = url.path(percentEncoded: false)
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
                skipped += 1
                continue
            }

            if isDir.boolValue {
                let (v, i) = discoverMedia(in: url, maxDepth: 3)
                if v.isEmpty && i.isEmpty {
                    skipped += 1
                } else {
                    videos.append(contentsOf: v)
                    images.append(contentsOf: i)
                }
            } else if SupportedVideoFormats.isSupported(url: url) {
                videos.append(url)
            } else if SupportedImageFormats.isSupported(url: url) {
                images.append(url)
            } else {
                skipped += 1
            }
        }

        return (videos, images, skipped)
    }

    private func discoverMedia(in directory: URL, maxDepth: Int) -> ([URL], [URL]) {
        guard maxDepth > 0 else { return ([], []) }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [])
        }

        var videos: [URL] = []
        var images: [URL] = []
        for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                let (subV, subI) = discoverMedia(in: item, maxDepth: maxDepth - 1)
                videos.append(contentsOf: subV)
                images.append(contentsOf: subI)
            } else if SupportedVideoFormats.isSupported(url: item) {
                videos.append(item)
            } else if SupportedImageFormats.isSupported(url: item) {
                images.append(item)
            }
        }
        return (videos, images)
    }

    private func allowedOpenPanelTypes(for mode: AppMode) -> [UTType] {
        if mode == .image {
            var types: [UTType] = [.image, .png, .jpeg, .heic, .tiff, .bmp]
            for ext in ["webp", "heif", "avif"] {
                if let uti = UTType(filenameExtension: ext) {
                    types.append(uti)
                }
            }
            return types
        }
        var types: [UTType] = [.movie, .quickTimeMovie, .mpeg4Movie]
        for ext in ["m4v", "mkv", "webm"] {
            if let uti = UTType(filenameExtension: ext) {
                types.append(uti)
            }
        }
        return types
    }
}
