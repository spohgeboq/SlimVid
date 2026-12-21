import Darwin
import Foundation
import SlimVidCore
import SlimVidHUD

struct BridgeJobDTO: Codable, Sendable {
    let id: String
    let kind: String // compress | download | intercept | image | image_url
    let mediaType: String // video | image
    let fileName: String
    let sourceURL: String?
    let preset: String
    let presetBadge: String
    let imageModel: String?
    let status: String // queued | downloading | downloaded | probing | compressing | processing | completed | cancelled | failed
    let statusDetail: String?
    let metadataSummary: String?
    let fraction: Double
    let etaText: String?
    let speed: Double?
    let downloadSpeedText: String?
    let isFinalizing: Bool
    let originalSizeBytes: Int64?
    let compressedSizeBytes: Int64?
    let originalSizeText: String?
    let compressedSizeText: String?
    let reductionPercentage: Int?
    let changeBadge: String?
    let originalDimensions: String?
    let outputDimensions: String?
    let outputFileName: String?
    let outputPath: String?
    let canCompress: Bool
    let canCompare: Bool
    let autoCopied: Bool
    let errorMessage: String?
    let createdAt: Double
}

struct BridgeHealthDTO: Codable, Sendable {
    let ok: Bool
    let version: String
    let ffmpegReady: Bool
    let ffmpegVersion: String?
    let ffmpegPath: String?
    let ytDlpReady: Bool
    let ytDlpVersion: String?
    let upscalerReady: Bool
    let upscalerModels: [String]
    let upscalerError: String?
    let autoCopyToClipboard: Bool
    let outputDirectory: String
    let activeJobs: Int
    let error: String?
}

struct BridgeSettingsDTO: Decodable, Sendable {
    let autoCopyToClipboard: Bool?
}

struct PickFilesRequestDTO: Decodable, Sendable {
    let mode: String? // video | image
    let preset: String?
    let model: String?
}

struct DownloadRequestDTO: Decodable, Sendable {
    let url: String
    let referer: String?
    let pageTitle: String?
    let directVideoUrls: [String]?
    let autoCompress: Bool?
    let preset: String?
    let startTime: String?
    let endTime: String?
}

struct ImageURLRequestDTO: Decodable, Sendable {
    let url: String
    let referer: String?
    let pageTitle: String?
    let preset: String?
    let model: String?
}

struct CompressDownloadedRequestDTO: Decodable, Sendable {
    let preset: String?
}

final class SSEHub: @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [Int32] = []
    private let sendQueue = DispatchQueue(label: "com.slimvid.bridge.sse", qos: .utility)
    private var heartbeatTimer: DispatchSourceTimer?

    init() {
        let timer = DispatchSource.makeTimerSource(queue: sendQueue)
        timer.schedule(deadline: .now() + 15, repeating: 15)
        timer.setEventHandler { [weak self] in
            self?.sendRaw(": ping\n\n")
        }
        timer.resume()
        self.heartbeatTimer = timer
    }

    func addClient(fd: Int32, initialSnapshotJSON: String) {
        let payload = "event: snapshot\ndata: \(initialSnapshotJSON)\n\n"
        sendQueue.async { [weak self] in
            guard let self else {
                Darwin.close(fd)
                return
            }
            if Self.writeAll(fd: fd, text: payload) {
                self.lock.withLock {
                    self.clients.append(fd)
                }
            } else {
                Darwin.close(fd)
            }
        }
    }

    func broadcast(event: String, jsonData: String) {
        let payload = "event: \(event)\ndata: \(jsonData)\n\n"
        sendRaw(payload)
    }

    func closeAll() {
        heartbeatTimer?.cancel()
        let fds: [Int32] = lock.withLock {
            let copy = clients
            clients.removeAll()
            return copy
        }
        for fd in fds {
            Darwin.close(fd)
        }
    }

    private func sendRaw(_ text: String) {
        sendQueue.async { [weak self] in
            guard let self else { return }
            let currentClients = self.lock.withLock { self.clients }
            guard !currentClients.isEmpty else { return }

            var deadFDs: [Int32] = []
            for fd in currentClients {
                if !Self.writeAll(fd: fd, text: text) {
                    deadFDs.append(fd)
                }
            }
            if !deadFDs.isEmpty {
                let deadSet = Set(deadFDs)
                self.lock.withLock {
                    self.clients.removeAll { deadSet.contains($0) }
                }
                for fd in deadFDs {
                    Darwin.close(fd)
                }
            }
        }
    }

    private static func writeAll(fd: Int32, text: String) -> Bool {
        let bytes = Array(text.utf8)
        var written = 0
        while written < bytes.count {
            let result = bytes.withUnsafeBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: written), bytes.count - written, 0)
            }
            if result <= 0 {
                if errno == EINTR { continue }
                return false
            }
            written += result
        }
        return true
    }
}

final class ChunkedUploadSession: @unchecked Sendable {
    let id: UUID
    let fileName: String
    let preset: CompressionPreset
    let kind: String
    let saveToDownloads: Bool
    let tempURL: URL
    let handle: FileHandle
    var bytesWritten: Int64 = 0

    init(
        id: UUID,
        fileName: String,
        preset: CompressionPreset,
        kind: String,
        saveToDownloads: Bool,
        tempURL: URL,
        handle: FileHandle
    ) {
        self.id = id
        self.fileName = fileName
        self.preset = preset
        self.kind = kind
        self.saveToDownloads = saveToDownloads
        self.tempURL = tempURL
        self.handle = handle
    }
}

private final class BridgeJobRecord: @unchecked Sendable {
    let id: UUID
    let kind: String // compress | download | intercept | image | image_url
    let mediaType: String // video | image
    var originalFileName: String
    let sourceURL: String?
    let referer: String?
    let pageTitle: String?
    let directVideoURLs: [String]
    let startTime: String?
    let endTime: String?
    let sectionDisplayRange: String?
    let autoCompressAfterDownload: Bool
    let saveToDownloads: Bool
    let saveBesideInput: Bool
    let uploadTempURL: URL?
    var downloadedFileURL: URL?
    var originalCompareURL: URL?
    var preset: CompressionPreset
    var imagePreset: ImageActionPreset
    var imageModel: UpscaleModel
    let createdAt: Double

    var status: String = "queued"
    var statusDetail: String?
    var metadata: VideoMetadata?
    var imageMetadata: ImageMetadata?
    var progress: ProgressUpdate?
    var imageProgress: ImageProgressUpdate?
    var downloadFraction: Double = 0
    var downloadEtaText: String?
    var downloadSpeedText: String?
    var downloadedSizeBytes: Int64?
    var result: CompressionResult?
    var imageResult: ImageProcessResult?
    var autoCopied: Bool = false
    var errorMessage: String?
    var task: Task<Void, Never>?

    init(
        id: UUID,
        kind: String,
        mediaType: String = "video",
        originalFileName: String,
        uploadTempURL: URL?,
        preset: CompressionPreset = .balanced,
        imagePreset: ImageActionPreset = .upscale2x,
        imageModel: UpscaleModel = .photo,
        saveToDownloads: Bool = true,
        saveBesideInput: Bool = false,
        sourceURL: String? = nil,
        referer: String? = nil,
        pageTitle: String? = nil,
        directVideoURLs: [String] = [],
        startTime: String? = nil,
        endTime: String? = nil,
        sectionDisplayRange: String? = nil,
        autoCompressAfterDownload: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.mediaType = mediaType
        self.originalFileName = originalFileName
        self.uploadTempURL = uploadTempURL
        self.preset = preset
        self.imagePreset = imagePreset
        self.imageModel = imageModel
        self.saveToDownloads = saveToDownloads
        self.saveBesideInput = saveBesideInput
        self.sourceURL = sourceURL
        self.referer = referer
        self.pageTitle = pageTitle
        self.directVideoURLs = directVideoURLs
        self.startTime = startTime
        self.endTime = endTime
        self.sectionDisplayRange = sectionDisplayRange
        self.autoCompressAfterDownload = autoCompressAfterDownload
        self.createdAt = Date().timeIntervalSince1970
    }

    var activeFileURL: URL? {
        imageResult?.outputURL ?? result?.outputURL ?? downloadedFileURL
    }

    func toDTO() -> BridgeJobDTO {
        if mediaType == "image" {
            let effectiveFraction: Double = {
                switch status {
                case "completed": return 1.0
                case "downloading": return downloadFraction
                case "processing": return imageProgress?.fraction ?? 0.08
                default: return 0.0
                }
            }()

            let origSize = imageResult?.originalSizeBytes ?? downloadedSizeBytes ?? imageMetadata?.fileSizeBytes
            let outSize = imageResult?.outputSizeBytes
            let outputURL = imageResult?.outputURL
            let canCompareNow: Bool = {
                guard status == "completed",
                      let orig = originalCompareURL,
                      let out = outputURL else { return false }
                let fm = FileManager.default
                return fm.fileExists(atPath: orig.path(percentEncoded: false))
                    && fm.fileExists(atPath: out.path(percentEncoded: false))
            }()

            let reductionPct: Int? = (imagePreset == .compressImage) ? imageResult?.reductionPercentage : nil

            return BridgeJobDTO(
                id: id.uuidString,
                kind: kind,
                mediaType: "image",
                fileName: originalFileName,
                sourceURL: sourceURL,
                preset: imagePreset.rawValue,
                presetBadge: imagePreset.shortBadge,
                imageModel: imagePreset.isUpscale ? imageModel.rawValue : nil,
                status: status,
                statusDetail: statusDetail ?? imageProgress?.statusText,
                metadataSummary: imageMetadata?.summaryLine,
                fraction: effectiveFraction,
                etaText: nil,
                speed: nil,
                downloadSpeedText: nil,
                isFinalizing: false,
                originalSizeBytes: origSize,
                compressedSizeBytes: outSize,
                originalSizeText: origSize.map { SlimVidFormatters.fileSize($0) },
                compressedSizeText: outSize.map { SlimVidFormatters.fileSize($0) },
                reductionPercentage: reductionPct,
                changeBadge: imageResult?.formattedChangeBadge,
                originalDimensions: imageResult?.originalDimensionsText ?? imageMetadata.map { "\($0.width)×\($0.height)" },
                outputDimensions: imageResult?.outputDimensionsText,
                outputFileName: outputURL?.lastPathComponent,
                outputPath: outputURL?.path(percentEncoded: false),
                canCompress: false,
                canCompare: canCompareNow,
                autoCopied: autoCopied,
                errorMessage: errorMessage,
                createdAt: createdAt
            )
        }

        let effectiveFraction: Double = {
            switch status {
            case "completed", "downloaded": return 1.0
            case "downloading": return downloadFraction
            case "compressing": return progress?.fraction ?? 0.0
            default: return 0.0
            }
        }()

        let effectiveEta: String? = {
            if status == "downloading" { return downloadEtaText }
            if status == "compressing" { return progress?.etaSeconds.map { SlimVidFormatters.eta($0) } }
            return nil
        }()

        let origSize = result?.originalSizeBytes ?? downloadedSizeBytes ?? metadata?.fileSizeBytes
        let outputURL = activeFileURL
        let canCompressNow = (status == "downloaded")
            && !preset.isAudioOnly
            && (downloadedFileURL.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } ?? false)

        return BridgeJobDTO(
            id: id.uuidString,
            kind: kind,
            mediaType: "video",
            fileName: originalFileName,
            sourceURL: sourceURL,
            preset: preset.rawValue,
            presetBadge: preset.shortBadge,
            imageModel: nil,
            status: status,
            statusDetail: statusDetail,
            metadataSummary: metadata?.summaryLine,
            fraction: effectiveFraction,
            etaText: effectiveEta,
            speed: status == "compressing" ? progress?.speed : nil,
            downloadSpeedText: status == "downloading" ? downloadSpeedText : nil,
            isFinalizing: status == "compressing" ? (progress?.isFinalizing ?? false) : false,
            originalSizeBytes: origSize,
            compressedSizeBytes: result?.compressedSizeBytes,
            originalSizeText: origSize.map { SlimVidFormatters.fileSize($0) },
            compressedSizeText: result.map { SlimVidFormatters.fileSize($0.compressedSizeBytes) },
            reductionPercentage: result?.reductionPercentage,
            changeBadge: result?.formattedChangeBadge,
            originalDimensions: nil,
            outputDimensions: nil,
            outputFileName: outputURL?.lastPathComponent,
            outputPath: outputURL?.path(percentEncoded: false),
            canCompress: canCompressNow,
            canCompare: false,
            autoCopied: autoCopied,
            errorMessage: errorMessage,
            createdAt: createdAt
        )
    }
}

final class BridgeState: @unchecked Sendable {
    let outputDirectory: URL
    let uploadsDirectory: URL
    let downloadsStagingDirectory: URL
    let interceptDirectory: URL
    let compareDirectory: URL
    let sseHub = SSEHub()

    private let lock = NSLock()
    private let runner = CompressionRunner()
    private let imageRunner = ImageProcessorRunner()
    private let downloader = WebDownloader()
    private let maxConcurrentJobs = 2

    private var binaries: FFmpegBinaries?
    private var ffmpegVersion: String?
    private var binaryError: String?
    private var ytDlpReady: Bool = false
    private var ytDlpVersion: String?
    private var upscaler: UpscalerInstallation?
    private var upscalerError: String?
    private var autoCopyToClipboard: Bool = true
    private var jobs: [BridgeJobRecord] = []
    private var runningIDs: Set<UUID> = []
    private var uploadSessions: [UUID: ChunkedUploadSession] = [:]

    init() {
        let fm = FileManager.default
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        self.outputDirectory = downloads

        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        let rootCache = caches.appendingPathComponent("SlimVidBridge", isDirectory: true)
        self.uploadsDirectory = rootCache.appendingPathComponent("uploads", isDirectory: true)
        self.downloadsStagingDirectory = rootCache.appendingPathComponent("downloads", isDirectory: true)
        self.interceptDirectory = rootCache.appendingPathComponent("intercept", isDirectory: true)
        self.compareDirectory = rootCache.appendingPathComponent("compare", isDirectory: true)

        try? fm.removeItem(at: rootCache)
        try? fm.createDirectory(at: uploadsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: downloadsStagingDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: interceptDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: compareDirectory, withIntermediateDirectories: true)

        if UserDefaults.standard.object(forKey: "SlimVidBridge.autoCopyToClipboard") != nil {
            self.autoCopyToClipboard = UserDefaults.standard.bool(forKey: "SlimVidBridge.autoCopyToClipboard")
        }

        refreshBinaries()
    }

    func updateSettings(_ dto: BridgeSettingsDTO) -> BridgeHealthDTO {
        if let autoCopy = dto.autoCopyToClipboard {
            lock.withLock {
                self.autoCopyToClipboard = autoCopy
            }
            UserDefaults.standard.set(autoCopy, forKey: "SlimVidBridge.autoCopyToClipboard")
        }
        return healthDTO()
    }

    func enqueueLocalFilesFromDisk(urls: [URL], preset: CompressionPreset) throws -> [BridgeJobDTO] {
        if lock.withLock({ binaries == nil }) {
            refreshBinaries()
        }
        guard lock.withLock({ binaries != nil }) else {
            throw SlimVidError.binariesNotFound(searchedPaths: FFmpegLocator.defaultCandidateDirectories)
        }

        var created: [BridgeJobDTO] = []
        for url in urls where SupportedVideoFormats.isSupported(url: url) {
            let record = BridgeJobRecord(
                id: UUID(),
                kind: "compress",
                mediaType: "video",
                originalFileName: url.lastPathComponent,
                uploadTempURL: url,
                preset: preset,
                saveToDownloads: false,
                saveBesideInput: true
            )
            let dto = lock.withLock { () -> BridgeJobDTO in
                jobs.append(record)
                return record.toDTO()
            }
            created.append(dto)
            broadcastJob(dto)
        }
        scheduleNextJobs()
        return created
    }

    func enqueueLocalImagesFromDisk(urls: [URL], preset: ImageActionPreset, model: UpscaleModel) throws -> [BridgeJobDTO] {
        if preset.isUpscale && lock.withLock({ upscaler == nil }) {
            refreshBinaries()
        }
        if preset.isUpscale && lock.withLock({ upscaler == nil }) {
            throw SlimVidImageError.upscalerNotInstalled(searchedPaths: [])
        }

        var created: [BridgeJobDTO] = []
        for url in urls where SupportedImageFormats.isSupported(url: url) {
            let record = BridgeJobRecord(
                id: UUID(),
                kind: "image",
                mediaType: "image",
                originalFileName: url.lastPathComponent,
                uploadTempURL: url,
                imagePreset: preset,
                imageModel: model,
                saveToDownloads: false,
                saveBesideInput: true
            )
            record.originalCompareURL = url
            let dto = lock.withLock { () -> BridgeJobDTO in
                jobs.append(record)
                return record.toDTO()
            }
            created.append(dto)
            broadcastJob(dto)
        }
        scheduleNextJobs()
        return created
    }

    func refreshBinaries() {
        do {
            let found = try FFmpegLocator.locate()
            lock.withLock {
                self.binaries = found
                self.binaryError = nil
            }
            Task {
                let version = await FFmpegLocator.readVersionSummary(for: found)
                self.lock.withLock { self.ffmpegVersion = version }
            }
        } catch {
            lock.withLock {
                self.binaries = nil
                self.ffmpegVersion = nil
                self.binaryError = error.localizedDescription
            }
        }

        if let ytURL = WebDownloader.locateYtDlp() {
            lock.withLock { self.ytDlpReady = true }
            Task {
                let v = await WebDownloader.readYtDlpVersion(at: ytURL)
                self.lock.withLock { self.ytDlpVersion = v }
            }
        } else {
            lock.withLock {
                self.ytDlpReady = false
                self.ytDlpVersion = nil
            }
        }

        do {
            let foundUpscaler = try ImageUpscalerLocator.locate()
            lock.withLock {
                self.upscaler = foundUpscaler
                self.upscalerError = nil
            }
        } catch {
            lock.withLock {
                self.upscaler = nil
                self.upscalerError = error.localizedDescription
            }
        }
    }

    func healthDTO() -> BridgeHealthDTO {
        lock.withLock {
            let activeCount = jobs.filter { Self.isActiveStatus($0.status) }.count
            return BridgeHealthDTO(
                ok: true,
                version: "1.4.0",
                ffmpegReady: binaries != nil,
                ffmpegVersion: ffmpegVersion,
                ffmpegPath: binaries?.ffmpegURL.path(percentEncoded: false),
                ytDlpReady: ytDlpReady,
                ytDlpVersion: ytDlpVersion,
                upscalerReady: upscaler != nil,
                upscalerModels: upscaler?.availableModels.map(\.rawValue) ?? [],
                upscalerError: upscalerError,
                autoCopyToClipboard: autoCopyToClipboard,
                outputDirectory: outputDirectory.path(percentEncoded: false),
                activeJobs: activeCount,
                error: binaryError
            )
        }
    }

    func allJobDTOs() -> [BridgeJobDTO] {
        lock.withLock { jobs.map { $0.toDTO() } }
    }

    func jobDTO(idString: String) -> BridgeJobDTO? {
        guard let uuid = UUID(uuidString: idString) else { return nil }
        return lock.withLock { jobs.first(where: { $0.id == uuid })?.toDTO() }
    }

    func snapshotJSON() -> String {
        encodeJSON(allJobDTOs())
    }

    // MARK: - Chunked Upload Sessions (for CSP-proof Variant A website upload interception)

    func startChunkedUpload(
        fileName: String,
        preset: CompressionPreset,
        kind: String,
        saveToDownloads: Bool
    ) throws -> UUID {
        let uploadID = UUID()
        try FileManager.default.createDirectory(at: uploadsDirectory, withIntermediateDirectories: true)
        let tempURL = uploadsDirectory.appendingPathComponent("\(uploadID.uuidString)_\(fileName)")
        guard FileManager.default.createFile(atPath: tempURL.path(percentEncoded: false), contents: nil),
              let handle = try? FileHandle(forWritingTo: tempURL) else {
            throw NSError(domain: "SlimVidUpload", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось создать временный файл загрузки"])
        }
        let session = ChunkedUploadSession(
            id: uploadID,
            fileName: fileName,
            preset: preset,
            kind: kind,
            saveToDownloads: saveToDownloads,
            tempURL: tempURL,
            handle: handle
        )
        lock.withLock {
            uploadSessions[uploadID] = session
        }
        return uploadID
    }

    func appendChunk(uploadID: UUID, data: Data) throws {
        let session: ChunkedUploadSession? = lock.withLock { uploadSessions[uploadID] }
        guard let session else {
            throw NSError(domain: "SlimVidUpload", code: 404, userInfo: [NSLocalizedDescriptionKey: "Сессия загрузки не найдена"])
        }
        try session.handle.write(contentsOf: data)
        lock.withLock {
            session.bytesWritten += Int64(data.count)
        }
    }

    func finishChunkedUpload(uploadID: UUID) throws -> BridgeJobDTO {
        let session: ChunkedUploadSession? = lock.withLock { uploadSessions.removeValue(forKey: uploadID) }
        guard let session else {
            throw NSError(domain: "SlimVidUpload", code: 404, userInfo: [NSLocalizedDescriptionKey: "Сессия загрузки не найдена"])
        }
        try? session.handle.close()
        guard session.bytesWritten > 0 else {
            try? FileManager.default.removeItem(at: session.tempURL)
            throw NSError(domain: "SlimVidUpload", code: 400, userInfo: [NSLocalizedDescriptionKey: "Получен пустой видеофайл"])
        }
        return try enqueueUploadedFile(
            jobID: uploadID,
            originalFileName: session.fileName,
            uploadTempURL: session.tempURL,
            preset: session.preset,
            kind: session.kind,
            saveToDownloads: session.saveToDownloads
        )
    }

    func abortChunkedUpload(uploadID: UUID) {
        let session: ChunkedUploadSession? = lock.withLock { uploadSessions.removeValue(forKey: uploadID) }
        guard let session else { return }
        try? session.handle.close()
        try? FileManager.default.removeItem(at: session.tempURL)
    }

    // MARK: - Enqueue Video Compression, Web Download & Image Processing

    func enqueueUploadedFile(
        jobID: UUID,
        originalFileName: String,
        uploadTempURL: URL,
        preset: CompressionPreset,
        kind: String = "compress",
        saveToDownloads: Bool = true
    ) throws -> BridgeJobDTO {
        if lock.withLock({ binaries == nil }) {
            refreshBinaries()
        }
        guard lock.withLock({ binaries != nil }) else {
            try? FileManager.default.removeItem(at: uploadTempURL)
            throw SlimVidError.binariesNotFound(searchedPaths: FFmpegLocator.defaultCandidateDirectories)
        }

        let record = BridgeJobRecord(
            id: jobID,
            kind: kind,
            mediaType: "video",
            originalFileName: originalFileName,
            uploadTempURL: uploadTempURL,
            preset: preset,
            saveToDownloads: saveToDownloads
        )
        let dto = lock.withLock { () -> BridgeJobDTO in
            jobs.append(record)
            return record.toDTO()
        }

        broadcastJob(dto)
        scheduleNextJobs()
        return dto
    }

    func enqueueUploadedImage(
        jobID: UUID,
        originalFileName: String,
        uploadTempURL: URL,
        preset: ImageActionPreset,
        model: UpscaleModel
    ) throws -> BridgeJobDTO {
        if preset.isUpscale && lock.withLock({ upscaler == nil }) {
            refreshBinaries()
        }
        if preset.isUpscale && lock.withLock({ upscaler == nil }) {
            try? FileManager.default.removeItem(at: uploadTempURL)
            throw SlimVidImageError.upscalerNotInstalled(searchedPaths: [])
        }

        let record = BridgeJobRecord(
            id: jobID,
            kind: "image",
            mediaType: "image",
            originalFileName: originalFileName,
            uploadTempURL: uploadTempURL,
            imagePreset: preset,
            imageModel: model,
            saveToDownloads: true,
            saveBesideInput: false
        )
        let dto = lock.withLock { () -> BridgeJobDTO in
            jobs.append(record)
            return record.toDTO()
        }

        broadcastJob(dto)
        scheduleNextJobs()
        return dto
    }

    func enqueueWebImage(request: ImageURLRequestDTO) throws -> BridgeJobDTO {
        guard WebDownloader.isHTTPURL(request.url) else {
            throw NSError(domain: "SlimVidImageDownload", code: 400, userInfo: [NSLocalizedDescriptionKey: "Поддерживаются только ссылки http:// и https://"])
        }
        let preset = ImageActionPreset(rawValue: request.preset ?? "") ?? .upscale2x
        let model = UpscaleModel(rawValue: request.model ?? "") ?? .photo

        if preset.isUpscale && lock.withLock({ upscaler == nil }) {
            refreshBinaries()
        }
        if preset.isUpscale && lock.withLock({ upscaler == nil }) {
            throw SlimVidImageError.upscalerNotInstalled(searchedPaths: [])
        }

        let fallbackName: String = {
            if let u = URL(string: request.url) {
                let last = u.lastPathComponent
                if !last.isEmpty && last != "/" { return WebDownloader.sanitizeTitle(last) }
            }
            return WebDownloader.sanitizeTitle(request.pageTitle ?? "Картинка с сайта")
        }()

        let record = BridgeJobRecord(
            id: UUID(),
            kind: "image_url",
            mediaType: "image",
            originalFileName: fallbackName,
            uploadTempURL: nil,
            imagePreset: preset,
            imageModel: model,
            saveToDownloads: true,
            saveBesideInput: false,
            sourceURL: request.url,
            referer: request.referer,
            pageTitle: request.pageTitle
        )
        let dto = lock.withLock { () -> BridgeJobDTO in
            jobs.append(record)
            return record.toDTO()
        }

        broadcastJob(dto)
        scheduleNextJobs()
        return dto
    }

    func enqueueWebDownload(request: DownloadRequestDTO) throws -> BridgeJobDTO {
        guard WebDownloader.isHTTPURL(request.url) else {
            throw NSError(domain: "SlimVidDownload", code: 400, userInfo: [NSLocalizedDescriptionKey: "Поддерживаются только ссылки http:// и https://"])
        }
        if lock.withLock({ binaries == nil }) {
            refreshBinaries()
        }
        guard lock.withLock({ binaries != nil }) else {
            throw SlimVidError.binariesNotFound(searchedPaths: FFmpegLocator.defaultCandidateDirectories)
        }

        let parsedSection = try WebDownloader.parseTimecodeSection(start: request.startTime, end: request.endTime)

        let preset = CompressionPreset(rawValue: request.preset ?? "") ?? .balanced
        let displayTitle = WebDownloader.sanitizeTitle(request.pageTitle ?? URL(string: request.url)?.host ?? "Видео с сайта")
        let jobID = UUID()

        let record = BridgeJobRecord(
            id: jobID,
            kind: "download",
            mediaType: "video",
            originalFileName: displayTitle,
            uploadTempURL: nil,
            preset: preset,
            saveToDownloads: true,
            sourceURL: request.url,
            referer: request.referer,
            pageTitle: request.pageTitle,
            directVideoURLs: request.directVideoUrls ?? [],
            startTime: request.startTime,
            endTime: request.endTime,
            sectionDisplayRange: parsedSection?.displayRange,
            autoCompressAfterDownload: request.autoCompress ?? false
        )

        let dto = lock.withLock { () -> BridgeJobDTO in
            jobs.append(record)
            return record.toDTO()
        }

        broadcastJob(dto)
        scheduleNextJobs()
        return dto
    }

    /// Triggers compression directly from disk on an already-downloaded job (zero re-upload!).
    func compressDownloadedJob(idString: String, preset: CompressionPreset) throws -> BridgeJobDTO {
        guard let uuid = UUID(uuidString: idString) else {
            throw NSError(domain: "SlimVidCompress", code: 404, userInfo: [NSLocalizedDescriptionKey: "Задача не найдена"])
        }
        if lock.withLock({ binaries == nil }) {
            refreshBinaries()
        }
        guard let binaries = lock.withLock({ self.binaries }) else {
            throw SlimVidError.binariesNotFound(searchedPaths: FFmpegLocator.defaultCandidateDirectories)
        }

        let (record, inputURL): (BridgeJobRecord, URL) = try lock.withLock {
            guard let rec = jobs.first(where: { $0.id == uuid }) else {
                throw NSError(domain: "SlimVidCompress", code: 404, userInfo: [NSLocalizedDescriptionKey: "Задача не найдена"])
            }
            guard let fileURL = rec.downloadedFileURL,
                  FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else {
                throw NSError(domain: "SlimVidCompress", code: 404, userInfo: [NSLocalizedDescriptionKey: "Скачанный файл не найден на диске"])
            }
            guard rec.status == "downloaded" || rec.status == "failed" || rec.status == "cancelled" else {
                throw NSError(domain: "SlimVidCompress", code: 409, userInfo: [NSLocalizedDescriptionKey: "Файл уже обрабатывается или сжат"])
            }
            rec.preset = preset
            rec.errorMessage = nil
            rec.status = "probing"
            rec.statusDetail = nil
            runningIDs.insert(rec.id)
            return (rec, fileURL)
        }

        let dto = lock.withLock { record.toDTO() }
        broadcastJob(dto)

        let task = Task { [weak self] in
            guard let self else { return }
            await self.runCompressionStage(
                record: record,
                inputURL: inputURL,
                deleteInputAfter: false,
                binaries: binaries
            )
        }
        lock.withLock { record.task = task }
        return dto
    }

    func cancelJob(idString: String) -> BridgeJobDTO? {
        guard let uuid = UUID(uuidString: idString) else { return nil }

        let (dto, taskToCancel, tempToRemove): (BridgeJobDTO?, Task<Void, Never>?, URL?) = lock.withLock {
            guard let record = jobs.first(where: { $0.id == uuid }) else { return (nil, nil, nil) }
            guard Self.isActiveStatus(record.status) else {
                return (record.toDTO(), nil, nil)
            }
            record.status = "cancelled"
            record.statusDetail = nil
            let t = record.task
            record.task = nil
            runningIDs.remove(uuid)
            let removable = record.saveBesideInput ? nil : record.uploadTempURL
            return (record.toDTO(), t, removable)
        }

        runner.cancel(jobID: uuid)
        imageRunner.cancel(jobID: uuid)
        downloader.cancel(jobID: uuid)
        taskToCancel?.cancel()
        if let tempToRemove {
            try? FileManager.default.removeItem(at: tempToRemove)
        }
        let dlStage = downloadsStagingDirectory.appendingPathComponent(uuid.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: dlStage)

        if let dto {
            broadcastJob(dto)
        }
        scheduleNextJobs()
        return dto
    }

    func removeJob(idString: String) -> Bool {
        guard let uuid = UUID(uuidString: idString) else { return false }
        _ = cancelJob(idString: idString)
        let (removed, filesToClean): (Bool, [URL]) = lock.withLock {
            guard let idx = jobs.firstIndex(where: { $0.id == uuid }) else { return (false, []) }
            let rec = jobs.remove(at: idx)
            var toClean: [URL] = []
            if rec.kind == "intercept", let url = rec.result?.outputURL {
                toClean.append(url)
            }
            if !rec.saveBesideInput, let orig = rec.originalCompareURL,
               orig.path.hasPrefix(compareDirectory.path) {
                toClean.append(orig)
            }
            return (true, toClean)
        }
        for url in filesToClean {
            try? FileManager.default.removeItem(at: url)
        }
        if removed {
            sseHub.broadcast(event: "job_removed", jsonData: #"{"id":"\#(uuid.uuidString)"}"#)
        }
        return removed
    }

    func clearFinishedJobs() {
        let filesToClean: [URL] = lock.withLock {
            var toClean: [URL] = []
            jobs.removeAll { rec in
                let finished = !Self.isActiveStatus(rec.status)
                if finished {
                    if rec.kind == "intercept", let url = rec.result?.outputURL {
                        toClean.append(url)
                    }
                    if !rec.saveBesideInput, let orig = rec.originalCompareURL,
                       orig.path.hasPrefix(compareDirectory.path) {
                        toClean.append(orig)
                    }
                }
                return finished
            }
            return toClean
        }
        for url in filesToClean {
            try? FileManager.default.removeItem(at: url)
        }
        sseHub.broadcast(event: "snapshot", jsonData: snapshotJSON())
    }

    func outputURL(forJobID idString: String) -> URL? {
        guard let uuid = UUID(uuidString: idString) else { return nil }
        return lock.withLock {
            jobs.first(where: { $0.id == uuid })?.activeFileURL
        }
    }

    func originalCompareURL(forJobID idString: String) -> URL? {
        guard let uuid = UUID(uuidString: idString) else { return nil }
        return lock.withLock {
            jobs.first(where: { $0.id == uuid })?.originalCompareURL
        }
    }

    func shutdown() {
        let tasks: [Task<Void, Never>] = lock.withLock {
            let list = jobs.compactMap(\.task)
            for job in jobs { job.task = nil }
            for session in uploadSessions.values {
                try? session.handle.close()
                try? FileManager.default.removeItem(at: session.tempURL)
            }
            uploadSessions.removeAll()
            return list
        }
        for t in tasks { t.cancel() }
        downloader.cancelAll()
        runner.cancelAll(waitBriefly: true)
        imageRunner.cancelAll(waitBriefly: true)
        sseHub.closeAll()
        try? FileManager.default.removeItem(at: uploadsDirectory)
        try? FileManager.default.removeItem(at: downloadsStagingDirectory)
        try? FileManager.default.removeItem(at: interceptDirectory)
        try? FileManager.default.removeItem(at: compareDirectory)
    }

    // MARK: - Scheduling & Workers

    private func scheduleNextJobs() {
        while true {
            let next: (BridgeJobRecord, FFmpegBinaries?, UpscalerInstallation?)? = lock.withLock {
                guard runningIDs.count < maxConcurrentJobs else { return nil }
                guard let candidate = jobs.first(where: { job in
                    guard job.status == "queued" else { return false }
                    if job.mediaType == "video" { return binaries != nil }
                    return true
                }) else { return nil }

                runningIDs.insert(candidate.id)
                if candidate.kind == "download" || candidate.kind == "image_url" {
                    candidate.status = "downloading"
                } else if candidate.mediaType == "image" {
                    candidate.status = "processing"
                } else {
                    candidate.status = "probing"
                }
                return (candidate, binaries, upscaler)
            }
            guard let (record, binaries, upscaler) = next else { break }
            broadcastJob(lock.withLock { record.toDTO() })

            if record.mediaType == "image" {
                if record.kind == "image_url" {
                    startWebImageJob(record: record, upscaler: upscaler, ffmpegURL: binaries?.ffmpegURL)
                } else if let inputURL = record.uploadTempURL {
                    let shouldDeleteInput = !record.saveBesideInput
                    let task = Task { [weak self] in
                        guard let self else { return }
                        await self.runImageProcessingStage(
                            record: record,
                            inputURL: inputURL,
                            deleteInputAfter: shouldDeleteInput,
                            upscaler: upscaler,
                            ffmpegURL: binaries?.ffmpegURL
                        )
                    }
                    lock.withLock { record.task = task }
                }
            } else if let binaries {
                if record.kind == "download" {
                    startDownloadJob(record: record, binaries: binaries)
                } else if let uploadURL = record.uploadTempURL {
                    let shouldDeleteInput = !record.saveBesideInput
                    let task = Task { [weak self] in
                        guard let self else { return }
                        await self.runCompressionStage(
                            record: record,
                            inputURL: uploadURL,
                            deleteInputAfter: shouldDeleteInput,
                            binaries: binaries
                        )
                    }
                    lock.withLock { record.task = task }
                }
            }
        }
    }

    private func startWebImageJob(
        record: BridgeJobRecord,
        upscaler: UpscalerInstallation?,
        ffmpegURL: URL?
    ) {
        let jobID = record.id
        let urlStr = record.sourceURL ?? ""
        let referer = record.referer
        let pageTitle = record.pageTitle
        let stagingDir = downloadsStagingDirectory.appendingPathComponent(jobID.uuidString, isDirectory: true)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let downloadingDTO: BridgeJobDTO = self.lock.withLock {
                    record.statusDetail = "Скачивание картинки…"
                    record.downloadFraction = 0.2
                    return record.toDTO()
                }
                self.broadcastJob(downloadingDTO)

                let downloaded = try await ImageDownloader.download(
                    urlString: urlStr,
                    referer: referer,
                    fallbackTitle: pageTitle,
                    destinationDirectory: stagingDir
                )

                if Task.isCancelled || self.lock.withLock({ record.status == "cancelled" }) {
                    try? FileManager.default.removeItem(at: stagingDir)
                    self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
                    return
                }

                let nextDTO: BridgeJobDTO = self.lock.withLock {
                    record.originalFileName = downloaded.fileName
                    record.downloadedSizeBytes = downloaded.fileSizeBytes
                    record.status = "processing"
                    record.statusDetail = "Подготовка…"
                    return record.toDTO()
                }
                self.broadcastJob(nextDTO)

                await self.runImageProcessingStage(
                    record: record,
                    inputURL: downloaded.fileURL,
                    deleteInputAfter: true,
                    cleanupDirectory: stagingDir,
                    upscaler: upscaler,
                    ffmpegURL: ffmpegURL
                )
            } catch SlimVidImageError.cancelled {
                try? FileManager.default.removeItem(at: stagingDir)
                self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stagingDir)
                self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
                self.finishWithState(jobID: jobID, record: record, status: "failed", error: error.localizedDescription)
            }
        }
        lock.withLock { record.task = task }
    }

    private func runImageProcessingStage(
        record: BridgeJobRecord,
        inputURL: URL,
        deleteInputAfter: Bool,
        cleanupDirectory: URL? = nil,
        upscaler: UpscalerInstallation?,
        ffmpegURL: URL?
    ) async {
        let jobID = record.id
        let originalFileName = lock.withLock { record.originalFileName }
        let preset = lock.withLock { record.imagePreset }
        let model = lock.withLock { record.imageModel }
        let saveBesideInput = lock.withLock { record.saveBesideInput }
        let targetDir = saveBesideInput ? inputURL.deletingLastPathComponent() : self.outputDirectory
        let stem = (originalFileName as NSString).deletingPathExtension
        let outputStem = stem.isEmpty ? "image" : stem

        // Preserve a copy of original image in compareDirectory (only for temp/web uploads)
        // so the Chrome extension can render an interactive Before/After slider!
        if !saveBesideInput {
            let ext = inputURL.pathExtension.isEmpty ? "png" : inputURL.pathExtension
            let compareCopyURL = compareDirectory.appendingPathComponent("\(jobID.uuidString)_orig.\(ext)")
            try? FileManager.default.createDirectory(at: compareDirectory, withIntermediateDirectories: true)
            if (try? FileManager.default.copyItem(at: inputURL, to: compareCopyURL)) != nil {
                lock.withLock { record.originalCompareURL = compareCopyURL }
            }
        } else {
            lock.withLock { record.originalCompareURL = inputURL }
        }

        defer {
            if deleteInputAfter {
                try? FileManager.default.removeItem(at: inputURL)
            }
            if let cleanupDirectory {
                try? FileManager.default.removeItem(at: cleanupDirectory)
            }
        }

        do {
            let meta = try ImageInspector.inspect(url: inputURL)
            let stillActive: Bool = lock.withLock {
                guard record.status == "processing" else { return false }
                record.imageMetadata = meta
                record.imageProgress = ImageProgressUpdate(fraction: 0.08, statusText: "Запуск \(preset.title)…")
                return true
            }
            guard stillActive && !Task.isCancelled else {
                completeJob(jobID: jobID)
                return
            }
            broadcastJob(lock.withLock { record.toDTO() })

            let result = try await imageRunner.process(
                jobID: jobID,
                inputURL: inputURL,
                metadata: meta,
                preset: preset,
                model: model,
                upscaler: upscaler,
                ffmpegURL: ffmpegURL,
                moveOriginalToTrash: false,
                outputDirectory: targetDir,
                outputStem: outputStem
            ) { [weak self] update in
                guard let self else { return }
                let dto: BridgeJobDTO? = self.lock.withLock {
                    guard record.status == "processing" else { return nil }
                    record.imageProgress = update
                    record.statusDetail = update.statusText
                    return record.toDTO()
                }
                if let dto { self.broadcastJob(dto) }
            }

            let shouldAutoCopy = lock.withLock { self.autoCopyToClipboard }
            let didAutoCopy = shouldAutoCopy ? MacOSActions.copyFileToPasteboard(url: result.outputURL) : false

            let doneDTO: BridgeJobDTO? = lock.withLock {
                guard record.status == "processing" else { return nil }
                record.imageResult = result
                record.autoCopied = didAutoCopy
                record.status = "completed"
                record.statusDetail = nil
                record.task = nil
                runningIDs.remove(jobID)
                return record.toDTO()
            }
            if let doneDTO {
                broadcastJob(doneDTO)
                presentFloatingPill(
                    FloatingPillPayload(
                        headline: result.formattedHeadline,
                        badgeText: result.formattedChangeBadge,
                        badgeIsPositive: result.badgeIsPositive,
                        subtitle: result.outputURL.lastPathComponent,
                        copiedToClipboard: didAutoCopy,
                        fileURLs: [result.outputURL]
                    )
                )
            }
            scheduleNextJobs()
        } catch SlimVidImageError.cancelled {
            finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
        } catch is CancellationError {
            finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
        } catch {
            finishWithState(jobID: jobID, record: record, status: "failed", error: error.localizedDescription)
        }
    }

    private func startDownloadJob(record: BridgeJobRecord, binaries: FFmpegBinaries) {
        let jobID = record.id
        let pageURL = record.sourceURL ?? ""
        let referer = record.referer
        let pageTitle = record.pageTitle
        let directURLs = record.directVideoURLs
        let startTime = record.startTime
        let endTime = record.endTime
        let sectionDisplayRange = record.sectionDisplayRange
        let preset = lock.withLock { record.preset }
        let audioOnlyFormat: String? = preset.isAudioOnly ? preset.outputExtension : nil
        let autoCompress = record.autoCompressAfterDownload && !preset.isAudioOnly
        let stagingDir = downloadsStagingDirectory.appendingPathComponent(jobID.uuidString, isDirectory: true)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let dlOutput = try await self.downloader.download(
                    jobID: jobID,
                    pageURL: pageURL,
                    referer: referer,
                    pageTitle: pageTitle,
                    directVideoURLs: directURLs,
                    stagingDirectory: stagingDir,
                    binaries: binaries,
                    startTime: startTime,
                    endTime: endTime,
                    audioOnlyFormat: audioOnlyFormat
                ) { [weak self] prog in
                    guard let self else { return }
                    let dto: BridgeJobDTO? = self.lock.withLock {
                        guard record.status == "downloading" else { return nil }
                        record.downloadFraction = prog.fraction
                        record.downloadEtaText = prog.etaText
                        record.downloadSpeedText = prog.speedText
                        record.statusDetail = prog.statusDetail
                        return record.toDTO()
                    }
                    if let dto { self.broadcastJob(dto) }
                }

                if Task.isCancelled || self.lock.withLock({ record.status == "cancelled" }) {
                    try? FileManager.default.removeItem(at: stagingDir)
                    self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
                    return
                }

                if autoCompress {
                    let dto: BridgeJobDTO = self.lock.withLock {
                        record.originalFileName = dlOutput.fileName
                        record.downloadedSizeBytes = dlOutput.fileSizeBytes
                        record.status = "probing"
                        record.statusDetail = nil
                        return record.toDTO()
                    }
                    self.broadcastJob(dto)

                    await self.runCompressionStage(
                        record: record,
                        inputURL: dlOutput.fileURL,
                        deleteInputAfter: true,
                        cleanupDirectory: stagingDir,
                        binaries: binaries
                    )
                } else {
                    let finalURL = try self.moveDownloadedFileSafely(from: dlOutput.fileURL, toDirectory: self.outputDirectory)
                    try? FileManager.default.removeItem(at: stagingDir)

                    let probedMeta = try? await FFprobeService.probe(
                        url: finalURL,
                        ffprobeURL: binaries.ffprobeURL,
                        allowAudioOnly: preset.isAudioOnly
                    )
                    let shouldAutoCopy = self.lock.withLock { self.autoCopyToClipboard }
                    let didAutoCopy = shouldAutoCopy ? MacOSActions.copyFileToPasteboard(url: finalURL) : false

                    let dto: BridgeJobDTO = self.lock.withLock {
                        record.originalFileName = finalURL.lastPathComponent
                        record.downloadedFileURL = finalURL
                        record.downloadedSizeBytes = dlOutput.fileSizeBytes
                        record.metadata = probedMeta
                        record.autoCopied = didAutoCopy
                        record.status = "downloaded"
                        record.statusDetail = nil
                        record.task = nil
                        self.runningIDs.remove(jobID)
                        return record.toDTO()
                    }
                    self.broadcastJob(dto)

                    let sizeText = SlimVidFormatters.fileSize(dlOutput.fileSizeBytes)
                    let pillHeadline = preset.isAudioOnly
                        ? "\(preset.shortBadge) · \(sizeText)"
                        : "Скачано · \(sizeText)"
                    let pillBadge = sectionDisplayRange ?? (preset.isAudioOnly ? "Звук" : "MP4")
                    self.presentFloatingPill(
                        FloatingPillPayload(
                            headline: pillHeadline,
                            badgeText: pillBadge,
                            badgeIsPositive: true,
                            subtitle: finalURL.lastPathComponent,
                            copiedToClipboard: didAutoCopy,
                            fileURLs: [finalURL]
                        )
                    )
                    self.scheduleNextJobs()
                }
            } catch SlimVidError.cancelled {
                try? FileManager.default.removeItem(at: stagingDir)
                self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stagingDir)
                self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
            } catch {
                try? FileManager.default.removeItem(at: stagingDir)
                self.finishWithState(jobID: jobID, record: record, status: "failed", error: error.localizedDescription)
            }
        }

        lock.withLock { record.task = task }
    }

    private func runCompressionStage(
        record: BridgeJobRecord,
        inputURL: URL,
        deleteInputAfter: Bool,
        cleanupDirectory: URL? = nil,
        binaries: FFmpegBinaries
    ) async {
        let jobID = record.id
        let originalFileName = lock.withLock { record.originalFileName }
        let preset = lock.withLock { record.preset }
        let saveToDownloads = lock.withLock { record.saveToDownloads }
        let saveBesideInput = lock.withLock { record.saveBesideInput }
        let kind = lock.withLock { record.kind }
        let targetDir: URL = {
            if saveBesideInput { return inputURL.deletingLastPathComponent() }
            return saveToDownloads ? self.outputDirectory : self.interceptDirectory
        }()
        let stem = (originalFileName as NSString).deletingPathExtension
        let outputStem = stem.isEmpty ? "video" : stem

        defer {
            if deleteInputAfter {
                try? FileManager.default.removeItem(at: inputURL)
            }
            if let cleanupDirectory {
                try? FileManager.default.removeItem(at: cleanupDirectory)
            }
        }

        do {
            let metadata = try await FFprobeService.probe(url: inputURL, ffprobeURL: binaries.ffprobeURL)
            let stillActive: Bool = lock.withLock {
                guard record.status == "probing" else { return false }
                record.metadata = metadata
                record.status = "compressing"
                record.statusDetail = nil
                record.progress = ProgressUpdate(fraction: 0, outTimeSeconds: 0, speed: nil, etaSeconds: nil)
                return true
            }
            guard stillActive && !Task.isCancelled else {
                completeJob(jobID: jobID)
                return
            }
            broadcastJob(lock.withLock { record.toDTO() })

            let result = try await runner.compress(
                jobID: jobID,
                inputURL: inputURL,
                metadata: metadata,
                preset: preset,
                binaries: binaries,
                moveOriginalToTrash: false,
                outputDirectory: targetDir,
                outputStem: outputStem
            ) { [weak self] update in
                guard let self else { return }
                let dto: BridgeJobDTO? = self.lock.withLock {
                    guard record.status == "compressing" else { return nil }
                    record.progress = update
                    return record.toDTO()
                }
                if let dto {
                    self.broadcastJob(dto)
                }
            }

            let shouldAutoCopy = lock.withLock { self.autoCopyToClipboard } && (kind != "intercept")
            let didAutoCopy = shouldAutoCopy ? MacOSActions.copyFileToPasteboard(url: result.outputURL) : false

            let doneDTO: BridgeJobDTO? = lock.withLock {
                guard record.status == "compressing" else { return nil }
                record.result = result
                record.autoCopied = didAutoCopy
                record.status = "completed"
                record.task = nil
                runningIDs.remove(jobID)
                return record.toDTO()
            }
            if let doneDTO {
                broadcastJob(doneDTO)
                if kind != "intercept" {
                    let fromStr = SlimVidFormatters.fileSize(result.originalSizeBytes)
                    let toStr = SlimVidFormatters.fileSize(result.compressedSizeBytes)
                    let badge = preset.isAudioOnly
                        ? "\(preset.shortBadge) \(result.formattedChangeBadge)"
                        : result.formattedChangeBadge
                    presentFloatingPill(
                        FloatingPillPayload(
                            headline: "\(fromStr) → \(toStr)",
                            badgeText: badge,
                            badgeIsPositive: result.reductionPercentage > 0 || preset.isAudioOnly,
                            subtitle: result.outputURL.lastPathComponent,
                            copiedToClipboard: didAutoCopy,
                            fileURLs: [result.outputURL]
                        )
                    )
                }
            }
            scheduleNextJobs()
        } catch SlimVidError.cancelled {
            finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
        } catch is CancellationError {
            finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
        } catch {
            finishWithState(jobID: jobID, record: record, status: "failed", error: error.localizedDescription)
        }
    }

    private func moveDownloadedFileSafely(from sourceURL: URL, toDirectory directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.isEmpty ? "mp4" : sourceURL.pathExtension
        let stem = WebDownloader.sanitizeTitle(sourceURL.deletingPathExtension().lastPathComponent)

        var attempt = 1
        while true {
            let name = attempt == 1 ? "\(stem).\(ext)" : "\(stem)_\(attempt).\(ext)"
            let dest = directory.appendingPathComponent(name, isDirectory: false)
            if !fm.fileExists(atPath: dest.path(percentEncoded: false)) {
                try fm.moveItem(at: sourceURL, to: dest)
                return dest
            }
            attempt += 1
        }
    }

    private func completeJob(jobID: UUID) {
        lock.withLock { _ = runningIDs.remove(jobID) }
        scheduleNextJobs()
    }

    private func finishWithState(jobID: UUID, record: BridgeJobRecord, status: String, error: String?) {
        let dto: BridgeJobDTO = lock.withLock {
            if record.status != "cancelled" {
                record.status = status
                record.errorMessage = error
            }
            record.statusDetail = nil
            record.task = nil
            runningIDs.remove(jobID)
            return record.toDTO()
        }
        broadcastJob(dto)
        scheduleNextJobs()
    }

    private func presentFloatingPill(_ payload: FloatingPillPayload) {
        Task { @MainActor in
            FloatingPillHUD.shared.show(payload)
        }
    }

    private func broadcastJob(_ dto: BridgeJobDTO) {
        sseHub.broadcast(event: "job", jsonData: encodeJSON(dto))
    }

    private func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func isActiveStatus(_ status: String) -> Bool {
        status == "queued" || status == "downloading" || status == "probing" || status == "compressing" || status == "processing"
    }
}
