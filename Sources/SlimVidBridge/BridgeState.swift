import Darwin
import Foundation
import SlimVidCore

struct BridgeJobDTO: Codable, Sendable {
    let id: String
    let fileName: String
    let preset: String
    let presetBadge: String
    let status: String // queued | probing | compressing | completed | cancelled | failed
    let metadataSummary: String?
    let fraction: Double
    let etaText: String?
    let speed: Double?
    let isFinalizing: Bool
    let originalSizeBytes: Int64?
    let compressedSizeBytes: Int64?
    let originalSizeText: String?
    let compressedSizeText: String?
    let reductionPercentage: Int?
    let changeBadge: String?
    let outputFileName: String?
    let outputPath: String?
    let errorMessage: String?
    let createdAt: Double
}

struct BridgeHealthDTO: Codable, Sendable {
    let ok: Bool
    let version: String
    let ffmpegReady: Bool
    let ffmpegVersion: String?
    let ffmpegPath: String?
    let outputDirectory: String
    let activeJobs: Int
    let error: String?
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

private final class BridgeJobRecord: @unchecked Sendable {
    let id: UUID
    let originalFileName: String
    let uploadTempURL: URL
    let preset: CompressionPreset
    let createdAt: Double

    var status: String = "queued"
    var metadata: VideoMetadata?
    var progress: ProgressUpdate?
    var result: CompressionResult?
    var errorMessage: String?
    var task: Task<Void, Never>?

    init(id: UUID, originalFileName: String, uploadTempURL: URL, preset: CompressionPreset) {
        self.id = id
        self.originalFileName = originalFileName
        self.uploadTempURL = uploadTempURL
        self.preset = preset
        self.createdAt = Date().timeIntervalSince1970
    }

    func toDTO() -> BridgeJobDTO {
        BridgeJobDTO(
            id: id.uuidString,
            fileName: originalFileName,
            preset: preset.rawValue,
            presetBadge: preset.shortBadge,
            status: status,
            metadataSummary: metadata?.summaryLine,
            fraction: status == "completed" ? 1.0 : (progress?.fraction ?? 0.0),
            etaText: progress?.etaSeconds.map { SlimVidFormatters.eta($0) },
            speed: progress?.speed,
            isFinalizing: progress?.isFinalizing ?? false,
            originalSizeBytes: result?.originalSizeBytes ?? metadata?.fileSizeBytes,
            compressedSizeBytes: result?.compressedSizeBytes,
            originalSizeText: (result?.originalSizeBytes ?? metadata?.fileSizeBytes).map { SlimVidFormatters.fileSize($0) },
            compressedSizeText: result.map { SlimVidFormatters.fileSize($0.compressedSizeBytes) },
            reductionPercentage: result?.reductionPercentage,
            changeBadge: result?.formattedChangeBadge,
            outputFileName: result?.outputURL.lastPathComponent,
            outputPath: result?.outputURL.path(percentEncoded: false),
            errorMessage: errorMessage,
            createdAt: createdAt
        )
    }
}

final class BridgeState: @unchecked Sendable {
    let outputDirectory: URL
    let uploadsDirectory: URL
    let sseHub = SSEHub()

    private let lock = NSLock()
    private let runner = CompressionRunner()
    private let maxConcurrentJobs = 2

    private var binaries: FFmpegBinaries?
    private var ffmpegVersion: String?
    private var binaryError: String?
    private var jobs: [BridgeJobRecord] = []
    private var runningIDs: Set<UUID> = []

    init() {
        let fm = FileManager.default
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        self.outputDirectory = downloads

        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
        self.uploadsDirectory = caches.appendingPathComponent("SlimVidBridge/uploads", isDirectory: true)

        // Clean up any leftover temp uploads from previous crashed runs.
        try? fm.removeItem(at: uploadsDirectory)
        try? fm.createDirectory(at: uploadsDirectory, withIntermediateDirectories: true)

        refreshBinaries()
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
                self.lock.withLock {
                    self.ffmpegVersion = version
                }
            }
        } catch {
            lock.withLock {
                self.binaries = nil
                self.ffmpegVersion = nil
                self.binaryError = error.localizedDescription
            }
        }
    }

    func healthDTO() -> BridgeHealthDTO {
        lock.withLock {
            let activeCount = jobs.filter { ["queued", "probing", "compressing"].contains($0.status) }.count
            return BridgeHealthDTO(
                ok: true,
                version: "1.0.0",
                ffmpegReady: binaries != nil,
                ffmpegVersion: ffmpegVersion,
                ffmpegPath: binaries?.ffmpegURL.path(percentEncoded: false),
                outputDirectory: outputDirectory.path(percentEncoded: false),
                activeJobs: activeCount,
                error: binaryError
            )
        }
    }

    func allJobDTOs() -> [BridgeJobDTO] {
        lock.withLock {
            jobs.map { $0.toDTO() }
        }
    }

    func snapshotJSON() -> String {
        encodeJSON(allJobDTOs())
    }

    func enqueueUploadedFile(
        jobID: UUID,
        originalFileName: String,
        uploadTempURL: URL,
        preset: CompressionPreset
    ) throws -> BridgeJobDTO {
        let currentBinaries: FFmpegBinaries? = lock.withLock { binaries }
        if currentBinaries == nil {
            refreshBinaries()
        }
        guard lock.withLock({ binaries != nil }) else {
            try? FileManager.default.removeItem(at: uploadTempURL)
            throw SlimVidError.binariesNotFound(searchedPaths: FFmpegLocator.defaultCandidateDirectories)
        }

        let record = BridgeJobRecord(
            id: jobID,
            originalFileName: originalFileName,
            uploadTempURL: uploadTempURL,
            preset: preset
        )
        let dto = lock.withLock { () -> BridgeJobDTO in
            jobs.append(record)
            return record.toDTO()
        }

        broadcastJob(dto)
        scheduleNextJobs()
        return dto
    }

    func cancelJob(idString: String) -> BridgeJobDTO? {
        guard let uuid = UUID(uuidString: idString) else { return nil }

        let (dto, taskToCancel, tempToRemove): (BridgeJobDTO?, Task<Void, Never>?, URL?) = lock.withLock {
            guard let record = jobs.first(where: { $0.id == uuid }) else { return (nil, nil, nil) }
            guard ["queued", "probing", "compressing"].contains(record.status) else {
                return (record.toDTO(), nil, nil)
            }
            record.status = "cancelled"
            let t = record.task
            record.task = nil
            runningIDs.remove(uuid)
            return (record.toDTO(), t, record.uploadTempURL)
        }

        runner.cancel(jobID: uuid)
        taskToCancel?.cancel()
        if let tempToRemove {
            try? FileManager.default.removeItem(at: tempToRemove)
        }
        if let dto {
            broadcastJob(dto)
        }
        scheduleNextJobs()
        return dto
    }

    func removeJob(idString: String) -> Bool {
        guard let uuid = UUID(uuidString: idString) else { return false }
        _ = cancelJob(idString: idString)
        let removed: Bool = lock.withLock {
            let before = jobs.count
            jobs.removeAll { $0.id == uuid }
            return jobs.count != before
        }
        if removed {
            sseHub.broadcast(event: "job_removed", jsonData: #"{"id":"\#(uuid.uuidString)"}"#)
        }
        return removed
    }

    func clearFinishedJobs() {
        lock.withLock {
            jobs.removeAll { !["queued", "probing", "compressing"].contains($0.status) }
        }
        sseHub.broadcast(event: "snapshot", jsonData: snapshotJSON())
    }

    func outputURL(forJobID idString: String) -> URL? {
        guard let uuid = UUID(uuidString: idString) else { return nil }
        return lock.withLock {
            jobs.first(where: { $0.id == uuid })?.result?.outputURL
        }
    }

    func shutdown() {
        let tasks: [Task<Void, Never>] = lock.withLock {
            let list = jobs.compactMap(\.task)
            for job in jobs {
                job.task = nil
            }
            return list
        }
        for t in tasks { t.cancel() }
        runner.cancelAll(waitBriefly: true)
        sseHub.closeAll()
        try? FileManager.default.removeItem(at: uploadsDirectory)
    }

    // MARK: - Scheduling

    private func scheduleNextJobs() {
        while true {
            let next: (BridgeJobRecord, FFmpegBinaries)? = lock.withLock {
                guard let binaries, runningIDs.count < maxConcurrentJobs else { return nil }
                guard let candidate = jobs.first(where: { $0.status == "queued" }) else { return nil }
                runningIDs.insert(candidate.id)
                candidate.status = "probing"
                return (candidate, binaries)
            }
            guard let (record, binaries) = next else { break }
            broadcastJob(lock.withLock { record.toDTO() })
            start(record: record, binaries: binaries)
        }
    }

    private func start(record: BridgeJobRecord, binaries: FFmpegBinaries) {
        let jobID = record.id
        let uploadURL = record.uploadTempURL
        let originalFileName = record.originalFileName
        let stem = (originalFileName as NSString).deletingPathExtension
        let outputStem = stem.isEmpty ? "video" : stem
        let preset = record.preset
        let outDir = self.outputDirectory

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                // Always clean up temporary uploaded copy after compression finishes or fails.
                try? FileManager.default.removeItem(at: uploadURL)
            }

            do {
                let metadata = try await FFprobeService.probe(url: uploadURL, ffprobeURL: binaries.ffprobeURL)
                let stillActive: Bool = self.lock.withLock {
                    guard record.status == "probing" else { return false }
                    record.metadata = metadata
                    record.status = "compressing"
                    record.progress = ProgressUpdate(fraction: 0, outTimeSeconds: 0, speed: nil, etaSeconds: nil)
                    return true
                }
                guard stillActive && !Task.isCancelled else {
                    self.completeJob(jobID: jobID)
                    return
                }
                self.broadcastJob(self.lock.withLock { record.toDTO() })

                let result = try await self.runner.compress(
                    jobID: jobID,
                    inputURL: uploadURL,
                    metadata: metadata,
                    preset: preset,
                    binaries: binaries,
                    moveOriginalToTrash: false,
                    outputDirectory: outDir,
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

                let doneDTO: BridgeJobDTO? = self.lock.withLock {
                    guard record.status == "compressing" else { return nil }
                    record.result = result
                    record.status = "completed"
                    record.task = nil
                    self.runningIDs.remove(jobID)
                    return record.toDTO()
                }
                if let doneDTO {
                    self.broadcastJob(doneDTO)
                }
                self.scheduleNextJobs()
            } catch SlimVidError.cancelled {
                self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
            } catch is CancellationError {
                self.finishWithState(jobID: jobID, record: record, status: "cancelled", error: nil)
            } catch {
                self.finishWithState(jobID: jobID, record: record, status: "failed", error: error.localizedDescription)
            }
        }

        lock.withLock {
            record.task = task
        }
    }

    private func completeJob(jobID: UUID) {
        lock.withLock {
            _ = runningIDs.remove(jobID)
        }
        scheduleNextJobs()
    }

    private func finishWithState(jobID: UUID, record: BridgeJobRecord, status: String, error: String?) {
        let dto: BridgeJobDTO = lock.withLock {
            if record.status != "cancelled" {
                record.status = status
                record.errorMessage = error
            }
            record.task = nil
            runningIDs.remove(jobID)
            return record.toDTO()
        }
        broadcastJob(dto)
        scheduleNextJobs()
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
}
