import AppKit
import Foundation
import Observation
import SlimVidCore
import SlimVidHUD
import UniformTypeIdentifiers

enum JobState: Equatable {
    case queued
    case probing
    case compressing(ProgressUpdate)
    case completed(CompressionResult)
    case cancelled
    case failed(String)

    var isActive: Bool {
        switch self {
        case .queued, .probing, .compressing:
            return true
        case .completed, .cancelled, .failed:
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
    var preset: CompressionPreset
    var state: JobState
    var metadata: VideoMetadata?
    var thumbnail: NSImage?
    var justCopied: Bool = false
    var autoCopied: Bool = false

    var task: Task<Void, Never>?

    init(inputURL: URL, preset: CompressionPreset) {
        self.id = UUID()
        self.inputURL = inputURL
        self.fileName = inputURL.lastPathComponent
        self.preset = preset
        self.state = .queued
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

    var selectedPreset: CompressionPreset = .balanced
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
    var banner: BannerMessage?

    private let runner = CompressionRunner()
    private var runningJobIDs: Set<UUID> = []

    // Batch tracking for end-of-queue macOS notification & multi-file auto-copy.
    private var batchActive = false
    private var batchCompletedCount = 0
    private var batchFailedCount = 0
    private var batchOriginalBytes: Int64 = 0
    private var batchCompressedBytes: Int64 = 0
    private var batchLastCompletedName: String?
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
            if case .completed = $0.state { return true }
            return false
        }.count
    }

    var finishedJobsCount: Int {
        jobs.filter { $0.state.isFinished }.count
    }

    var totalSavedBytes: Int64 {
        jobs.reduce(0) { sum, job in
            if case .completed(let res) = job.state {
                return sum + max(0, res.savedBytes)
            }
            return sum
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
    }

    func enqueue(urls: [URL]) {
        guard !urls.isEmpty else { return }

        if binaries == nil {
            detectBinaries()
        }
        guard binaries != nil else {
            showBanner(
                .error,
                text: binaryError ?? "FFmpeg не найден. Установите его через Homebrew: brew install ffmpeg-full"
            )
            return
        }

        let (videoURLs, skippedCount) = expandAndFilter(urls: urls)

        if videoURLs.isEmpty {
            if skippedCount > 0 {
                showBanner(
                    .warning,
                    text: "Поддерживаются только видео: .mov, .mp4, .m4v, .mkv, .webm"
                )
            }
            return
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

        for url in videoURLs {
            let stdPath = url.standardizedFileURL.path
            if activePaths.contains(stdPath) || seenInDrop.contains(stdPath) {
                duplicateCount += 1
                continue
            }
            seenInDrop.insert(stdPath)

            let job = VideoJob(inputURL: url, preset: selectedPreset)
            jobs.append(job)
            addedCount += 1

            Task {
                let thumb = await ThumbnailService.generateThumbnail(for: url)
                job.thumbnail = thumb
            }
        }

        if addedCount > 0 && !batchActive {
            resetBatchStats()
            batchActive = true
        }

        if skippedCount > 0 && duplicateCount > 0 {
            showBanner(.info, text: "Добавлено: \(addedCount). Пропущено неподдерживаемых: \(skippedCount), дубликатов: \(duplicateCount).")
        } else if skippedCount > 0 {
            showBanner(.info, text: "Добавлено видео: \(addedCount). Пропущено неподдерживаемых файлов: \(skippedCount).")
        } else if duplicateCount > 0 && addedCount == 0 {
            showBanner(.info, text: "Эти видео уже находятся в очереди.")
        }

        scheduleNextJobs()
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "Выберите видео для сжатия"
        panel.prompt = "Сжать"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = allowedOpenPanelTypes()

        if panel.runModal() == .OK {
            enqueue(urls: panel.urls)
        }
    }

    func cancelJob(_ job: VideoJob) {
        switch job.state {
        case .queued:
            job.state = .cancelled
            checkBatchCompletion()
        case .probing, .compressing:
            job.state = .cancelled
            runner.cancel(jobID: job.id)
            job.task?.cancel()
            runningJobIDs.remove(job.id)
            scheduleNextJobs()
            checkBatchCompletion()
        case .completed, .cancelled, .failed:
            break
        }
    }

    func cancelAllActive() {
        for job in jobs where job.state.isActive {
            job.state = .cancelled
            runner.cancel(jobID: job.id)
            job.task?.cancel()
        }
        runningJobIDs.removeAll()
        batchActive = false
    }

    func retryJob(_ job: VideoJob) {
        guard !job.state.isActive else { return }
        if binaries == nil {
            detectBinaries()
        }
        guard binaries != nil else {
            showBanner(.error, text: binaryError ?? "FFmpeg не найден.")
            return
        }

        job.preset = selectedPreset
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
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() {
        jobs.removeAll { $0.state.isFinished }
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copyFileToPasteboard(_ job: VideoJob, url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])

        job.justCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            job.justCopied = false
        }
    }

    func dismissBanner() {
        bannerDismissTask?.cancel()
        banner = nil
    }

    func shutdown() {
        for job in jobs {
            job.task?.cancel()
        }
        runner.cancelAll(waitBriefly: true)
    }

    // MARK: - Scheduling

    private func scheduleNextJobs() {
        guard let binaries else { return }

        while runningJobIDs.count < maxConcurrentJobs {
            guard let nextJob = jobs.first(where: { $0.state == .queued }) else {
                break
            }
            start(job: nextJob, binaries: binaries)
        }
    }

    private func start(job: VideoJob, binaries: FFmpegBinaries) {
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
                self.batchCompletedOutputURLs.append(result.outputURL)

                if self.autoCopyToClipboard {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.writeObjects([result.outputURL as NSURL])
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
                headline = "\(batchCompletedCount) файлов: \(fromStr) → \(toStr)"
                subtitle = saved > 0 ? "Сэкономлено \(SlimVidFormatters.fileSize(saved))" : "Очередь завершена"
            }

            FloatingPillHUD.shared.show(
                FloatingPillPayload(
                    headline: headline,
                    badgeText: changeBadge,
                    badgeIsPositive: pct > 0,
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

    // MARK: - File Expansion & Filtering

    private func expandAndFilter(urls: [URL]) -> (supported: [URL], skippedCount: Int) {
        var result: [URL] = []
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
                let discovered = discoverVideos(in: url, maxDepth: 3)
                if discovered.isEmpty {
                    skipped += 1
                } else {
                    result.append(contentsOf: discovered)
                }
            } else if SupportedVideoFormats.isSupported(url: url) {
                result.append(url)
            } else {
                skipped += 1
            }
        }

        return (result, skipped)
    }

    private func discoverVideos(in directory: URL, maxDepth: Int) -> [URL] {
        guard maxDepth > 0 else { return [] }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var found: [URL] = []
        for item in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                found.append(contentsOf: discoverVideos(in: item, maxDepth: maxDepth - 1))
            } else if SupportedVideoFormats.isSupported(url: item) {
                found.append(item)
            }
        }
        return found
    }

    private func allowedOpenPanelTypes() -> [UTType] {
        var types: [UTType] = [.movie, .quickTimeMovie, .mpeg4Movie]
        for ext in ["m4v", "mkv", "webm"] {
            if let uti = UTType(filenameExtension: ext) {
                types.append(uti)
            }
        }
        return types
    }
}
