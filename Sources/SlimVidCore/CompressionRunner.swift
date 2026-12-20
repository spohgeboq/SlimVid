import Foundation

/// Runs FFmpeg compression jobs safely via `Process`, tracking active processes for clean cancellation.
public final class CompressionRunner: @unchecked Sendable {
    private let pathResolver: OutputPathResolver
    private let lock = NSLock()
    private var activeProcesses: [UUID: Process] = [:]
    private var cancelledJobIDs: Set<UUID> = []

    public init(pathResolver: OutputPathResolver = OutputPathResolver()) {
        self.pathResolver = pathResolver
    }

    public func compress(
        jobID: UUID,
        inputURL: URL,
        metadata: VideoMetadata,
        preset: CompressionPreset,
        binaries: FFmpegBinaries,
        moveOriginalToTrash: Bool,
        outputDirectory: URL? = nil,
        outputStem: String? = nil,
        onProgress: @escaping @Sendable (ProgressUpdate) -> Void
    ) async throws -> CompressionResult {
        if isCancelled(jobID: jobID) {
            clearCancelledFlag(jobID: jobID)
            throw SlimVidError.cancelled
        }

        if preset.isAudioOnly && !metadata.hasAudio {
            throw SlimVidError.noAudioStream(inputURL.lastPathComponent)
        }

        let startTime = Date()
        if let outputDirectory {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        }
        let reservedDestination = pathResolver.resolveUniqueOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            outputStem: outputStem,
            suffix: preset.outputSuffix,
            fileExtension: preset.outputExtension,
            reserve: true
        )
        let temporaryURL = pathResolver.makeTemporaryOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            fileExtension: preset.outputExtension,
            jobID: jobID
        )

        // Ensure stale temp file cannot interfere.
        try? FileManager.default.removeItem(at: temporaryURL)

        let arguments = FFmpegCommandBuilder.buildArguments(
            inputURL: inputURL,
            outputURL: temporaryURL,
            metadata: metadata,
            preset: preset
        )

        let parser = ProgressParser(totalDurationSeconds: metadata.durationSeconds, startTime: startTime)

        do {
            let (exitCode, stderrText) = try await runFFmpegProcess(
                jobID: jobID,
                ffmpegURL: binaries.ffmpegURL,
                arguments: arguments,
                parser: parser,
                onProgress: onProgress
            )

            if isCancelled(jobID: jobID) {
                cleanupFailedRun(temporaryURL: temporaryURL, reservedDestination: reservedDestination)
                clearCancelledFlag(jobID: jobID)
                throw SlimVidError.cancelled
            }

            guard exitCode == 0 else {
                cleanupFailedRun(temporaryURL: temporaryURL, reservedDestination: reservedDestination)
                throw SlimVidError.ffmpegFailed(code: exitCode, stderr: stderrText)
            }

            // Validate temporary output exists and is non-empty before moving into place.
            let tempSize = fileSize(at: temporaryURL)
            guard tempSize > 0 else {
                cleanupFailedRun(temporaryURL: temporaryURL, reservedDestination: reservedDestination)
                throw SlimVidError.outputFileMissing
            }

            let finalURL = try pathResolver.finalizeOutput(
                from: temporaryURL,
                preferredDestination: reservedDestination,
                inputURL: inputURL,
                outputDirectory: outputDirectory,
                outputStem: outputStem,
                suffix: preset.outputSuffix,
                fileExtension: preset.outputExtension
            )

            let finalSize = fileSize(at: finalURL)
            guard finalSize > 0 else {
                throw SlimVidError.outputFileMissing
            }

            let originalSize = metadata.fileSizeBytes > 0 ? metadata.fileSizeBytes : fileSize(at: inputURL)

            // Optional: safely move original to macOS Trash strictly via FileManager.trashItem.
            var originalTrashed = false
            var trashWarning: String? = nil
            if moveOriginalToTrash {
                let inputStd = inputURL.standardizedFileURL.path
                let outputStd = finalURL.standardizedFileURL.path
                if inputStd != outputStd {
                    do {
                        try FileManager.default.trashItem(at: inputURL, resultingItemURL: nil)
                        originalTrashed = true
                    } catch {
                        trashWarning = "Не удалось переместить оригинал в Корзину: \(error.localizedDescription)"
                    }
                }
            }

            let elapsed = max(0.01, Date().timeIntervalSince(startTime))
            return CompressionResult(
                outputURL: finalURL,
                originalSizeBytes: originalSize,
                compressedSizeBytes: finalSize,
                elapsedSeconds: elapsed,
                originalTrashed: originalTrashed,
                trashWarning: trashWarning
            )
        } catch {
            cleanupFailedRun(temporaryURL: temporaryURL, reservedDestination: reservedDestination)
            clearCancelledFlag(jobID: jobID)
            throw error
        }
    }

    public func cancel(jobID: UUID) {
        let processToStop: Process? = lock.withLock {
            cancelledJobIDs.insert(jobID)
            return activeProcesses[jobID]
        }

        guard let process = processToStop, process.isRunning else { return }
        terminateGracefully(process: process)
    }

    /// Terminates every active ffmpeg process (used on app quit or "Cancel All").
    public func cancelAll(waitBriefly: Bool = false) {
        let processes: [Process] = lock.withLock {
            for id in activeProcesses.keys {
                cancelledJobIDs.insert(id)
            }
            return Array(activeProcesses.values)
        }

        for process in processes where process.isRunning {
            process.terminate()
        }

        if waitBriefly {
            let deadline = Date().addingTimeInterval(0.6)
            while Date() < deadline && processes.contains(where: { $0.isRunning }) {
                Thread.sleep(forTimeInterval: 0.05)
            }
            for process in processes where process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        } else {
            for process in processes where process.isRunning {
                terminateGracefully(process: process)
            }
        }
    }

    private func terminateGracefully(process: Process) {
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            if process.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    private func isCancelled(jobID: UUID) -> Bool {
        lock.withLock { cancelledJobIDs.contains(jobID) }
    }

    private func clearCancelledFlag(jobID: UUID) {
        lock.withLock { _ = cancelledJobIDs.remove(jobID) }
    }

    private func cleanupFailedRun(temporaryURL: URL, reservedDestination: URL) {
        try? FileManager.default.removeItem(at: temporaryURL)
        pathResolver.releaseReservation(for: reservedDestination)
    }

    private func fileSize(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize {
            return Int64(size)
        }
        let path = url.path(percentEncoded: false)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = attrs[.size] as? NSNumber {
            return size.int64Value
        }
        return 0
    }

    private func runFFmpegProcess(
        jobID: UUID,
        ffmpegURL: URL,
        arguments: [String],
        parser: ProgressParser,
        onProgress: @escaping @Sendable (ProgressUpdate) -> Void
    ) async throws -> (Int32, String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = ffmpegURL
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let ioQueue = DispatchQueue(label: "com.slimvid.ffmpeg.io.\(jobID.uuidString)")
            let stderrBuffer = CappedErrorBuffer(maxBytes: 16_384)

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    ioQueue.async {
                        let updates = parser.ingest(data: chunk)
                        for update in updates {
                            onProgress(update)
                        }
                    }
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    ioQueue.async {
                        stderrBuffer.append(chunk)
                    }
                }
            }

            process.terminationHandler = { [weak self] terminated in
                self?.lock.withLock {
                    _ = self?.activeProcesses.removeValue(forKey: jobID)
                }

                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                let stderrString: String = ioQueue.sync {
                    if !tailOut.isEmpty {
                        let updates = parser.ingest(data: tailOut)
                        for update in updates {
                            onProgress(update)
                        }
                    }
                    if !tailErr.isEmpty {
                        stderrBuffer.append(tailErr)
                    }
                    return stderrBuffer.stringValue
                }

                try? stdoutPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForReading.close()

                continuation.resume(returning: (terminated.terminationStatus, stderrString))
            }

            let cancelledBeforeStart: Bool = lock.withLock {
                if cancelledJobIDs.contains(jobID) {
                    return true
                }
                activeProcesses[jobID] = process
                return false
            }

            if cancelledBeforeStart {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: (-1, ""))
                return
            }

            do {
                try process.run()
            } catch {
                lock.withLock {
                    _ = activeProcesses.removeValue(forKey: jobID)
                }
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}

private final class CappedErrorBuffer: @unchecked Sendable {
    private let maxBytes: Int
    private var data = Data()

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func append(_ chunk: Data) {
        data.append(chunk)
        if data.count > maxBytes {
            data.removeFirst(data.count - maxBytes)
        }
    }

    var stringValue: String {
        String(data: data, encoding: .utf8) ?? ""
    }
}
