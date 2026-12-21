import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Runs local image pipelines (AI Upscaling via upscayl-bin Metal/Vulkan, Apple Vision
/// background removal on Neural Engine, and smart native compression) with clean cancellation.
public final class ImageProcessorRunner: @unchecked Sendable {
    public static let maxUpscaledLongEdge = 8192

    private let pathResolver: OutputPathResolver
    private let lock = NSLock()
    private var activeProcesses: [UUID: Process] = [:]
    private var cancelledJobIDs: Set<UUID> = []

    public init(pathResolver: OutputPathResolver = OutputPathResolver()) {
        self.pathResolver = pathResolver
    }

    public func process(
        jobID: UUID,
        inputURL: URL,
        metadata: ImageMetadata,
        preset: ImageActionPreset,
        model: UpscaleModel = .photo,
        upscaler: UpscalerInstallation? = nil,
        ffmpegURL: URL? = nil,
        moveOriginalToTrash: Bool = false,
        outputDirectory: URL? = nil,
        outputStem: String? = nil,
        onProgress: @escaping @Sendable (ImageProgressUpdate) -> Void
    ) async throws -> ImageProcessResult {
        if isCancelled(jobID: jobID) {
            clearCancelledFlag(jobID: jobID)
            throw SlimVidImageError.cancelled
        }

        if let outputDirectory {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        }

        switch preset {
        case .upscale2x, .upscale4x:
            let installation = try upscaler ?? ImageUpscalerLocator.locate()
            return try await runUpscale(
                jobID: jobID,
                inputURL: inputURL,
                metadata: metadata,
                preset: preset,
                preferredModel: model,
                installation: installation,
                moveOriginalToTrash: moveOriginalToTrash,
                outputDirectory: outputDirectory,
                outputStem: outputStem,
                onProgress: onProgress
            )

        case .removeBackground:
            return try await runBackgroundRemoval(
                jobID: jobID,
                inputURL: inputURL,
                metadata: metadata,
                moveOriginalToTrash: moveOriginalToTrash,
                outputDirectory: outputDirectory,
                outputStem: outputStem,
                onProgress: onProgress
            )

        case .compressImage:
            return try await runImageCompression(
                jobID: jobID,
                inputURL: inputURL,
                metadata: metadata,
                ffmpegURL: ffmpegURL,
                moveOriginalToTrash: moveOriginalToTrash,
                outputDirectory: outputDirectory,
                outputStem: outputStem,
                onProgress: onProgress
            )
        }
    }

    public func cancel(jobID: UUID) {
        let proc: Process? = lock.withLock {
            cancelledJobIDs.insert(jobID)
            return activeProcesses[jobID]
        }
        guard let proc, proc.isRunning else { return }
        let pid = proc.processIdentifier
        proc.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.2) {
            if proc.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    public func cancelAll(waitBriefly: Bool = false) {
        let procs: [Process] = lock.withLock {
            for id in activeProcesses.keys {
                cancelledJobIDs.insert(id)
            }
            return Array(activeProcesses.values)
        }
        for p in procs where p.isRunning {
            p.terminate()
        }
        if waitBriefly {
            let deadline = Date().addingTimeInterval(0.6)
            while Date() < deadline && procs.contains(where: { $0.isRunning }) {
                Thread.sleep(forTimeInterval: 0.05)
            }
            for p in procs where p.isRunning {
                kill(p.processIdentifier, SIGKILL)
            }
        }
    }

    // MARK: - 1) AI Upscale (upscayl-bin on Apple Silicon GPU via MoltenVK/Metal)

    private func runUpscale(
        jobID: UUID,
        inputURL: URL,
        metadata: ImageMetadata,
        preset: ImageActionPreset,
        preferredModel: UpscaleModel,
        installation: UpscalerInstallation,
        moveOriginalToTrash: Bool,
        outputDirectory: URL?,
        outputStem: String?,
        onProgress: @escaping @Sendable (ImageProgressUpdate) -> Void
    ) async throws -> ImageProcessResult {
        guard let resolvedModel = installation.resolvedModel(preferred: preferredModel) else {
            throw SlimVidImageError.modelMissing(preferredModel.modelName)
        }

        let startTime = Date()
        let scale = preset.upscaleFactor ?? 2
        let desiredW = metadata.width * scale
        let desiredH = metadata.height * scale
        let longEdge = max(desiredW, desiredH)
        let wasCapped = longEdge > Self.maxUpscaledLongEdge

        let cappedResizeArg: String? = {
            guard wasCapped else { return nil }
            let ratio = Double(Self.maxUpscaledLongEdge) / Double(longEdge)
            let w = max(2, Int((Double(desiredW) * ratio).rounded()))
            let h = max(2, Int((Double(desiredH) * ratio).rounded()))
            return "\(w)x\(h)"
        }()

        let outExt = "png"
        let reservedDestination = pathResolver.resolveUniqueOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            outputStem: outputStem,
            suffix: preset.outputSuffix,
            fileExtension: outExt,
            reserve: true
        )
        let temporaryOutURL = pathResolver.makeTemporaryOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            fileExtension: outExt,
            jobID: jobID
        )
        try? FileManager.default.removeItem(at: temporaryOutURL)

        // Convert HEIC/AVIF/TIFF/BMP or EXIF-rotated photos into an upright lossless temp PNG
        // because stb_image inside upscayl-bin only decodes PNG/JPG/WEBP without EXIF rotation.
        let needsPreconvert = !["png", "jpg", "jpeg", "webp"].contains(metadata.format.lowercased())
            || metadata.orientation != 1
        var normalizedInputURL = inputURL
        var tempPreconvertURL: URL?

        defer {
            if let tempPreconvertURL {
                try? FileManager.default.removeItem(at: tempPreconvertURL)
            }
        }

        do {
            if needsPreconvert {
                onProgress(ImageProgressUpdate(fraction: 0.04, statusText: "Подготовка \(metadata.format.uppercased())…"))
                let preURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(".slimvid_in_\(jobID.uuidString.prefix(8)).png")
                let cgImage = try ImageInspector.loadOrientedCGImage(from: inputURL)
                try ImageInspector.write(cgImage: cgImage, to: preURL, type: .png)
                normalizedInputURL = preURL
                tempPreconvertURL = preURL
            }

            if isCancelled(jobID: jobID) {
                cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
                clearCancelledFlag(jobID: jobID)
                throw SlimVidImageError.cancelled
            }

            onProgress(ImageProgressUpdate(fraction: 0.08, statusText: "AI-апскейл \(scale)× (\(resolvedModel.title))…"))

            var args: [String] = [
                "-i", normalizedInputURL.path(percentEncoded: false),
                "-o", temporaryOutURL.path(percentEncoded: false),
                "-m", installation.modelsDirectoryURL.path(percentEncoded: false),
                "-n", resolvedModel.modelName,
                "-z", "\(resolvedModel.nativeScale)",
                "-f", "png"
            ]
            if let resizeArg = cappedResizeArg {
                args += ["-r", resizeArg]
            } else {
                args += ["-s", "\(scale)"]
            }

            let (exitCode, stderrText) = try await runUpscalerProcess(
                jobID: jobID,
                executableURL: installation.binaryURL,
                arguments: args,
                scale: scale,
                modelTitle: resolvedModel.title,
                onProgress: onProgress
            )

            if isCancelled(jobID: jobID) {
                cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
                clearCancelledFlag(jobID: jobID)
                throw SlimVidImageError.cancelled
            }

            guard exitCode == 0 else {
                cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
                throw SlimVidImageError.upscalerFailed(code: exitCode, stderr: stderrText)
            }

            let tempSize = ImageInspector.fileSizeBytes(at: temporaryOutURL)
            guard tempSize > 0 else {
                cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
                throw SlimVidImageError.outputMissing
            }

            let finalURL = try pathResolver.finalizeOutput(
                from: temporaryOutURL,
                preferredDestination: reservedDestination,
                inputURL: inputURL,
                outputDirectory: outputDirectory,
                outputStem: outputStem,
                suffix: preset.outputSuffix,
                fileExtension: outExt
            )

            let outMeta = try ImageInspector.inspect(url: finalURL)
            let (trashed, trashWarn) = maybeTrashOriginal(
                moveOriginalToTrash: moveOriginalToTrash,
                inputURL: inputURL,
                finalURL: finalURL
            )

            let elapsed = max(0.01, Date().timeIntervalSince(startTime))
            return ImageProcessResult(
                outputURL: finalURL,
                preset: preset,
                model: resolvedModel,
                originalWidth: metadata.width,
                originalHeight: metadata.height,
                outputWidth: outMeta.width,
                outputHeight: outMeta.height,
                originalSizeBytes: metadata.fileSizeBytes > 0 ? metadata.fileSizeBytes : ImageInspector.fileSizeBytes(at: inputURL),
                outputSizeBytes: outMeta.fileSizeBytes,
                elapsedSeconds: elapsed,
                wasCapped: wasCapped,
                originalTrashed: trashed,
                trashWarning: trashWarn
            )
        } catch {
            cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
            clearCancelledFlag(jobID: jobID)
            throw error
        }
    }

    // MARK: - 2) Native Apple Vision Background Removal (macOS 14+ Neural Engine)

    private func runBackgroundRemoval(
        jobID: UUID,
        inputURL: URL,
        metadata: ImageMetadata,
        moveOriginalToTrash: Bool,
        outputDirectory: URL?,
        outputStem: String?,
        onProgress: @escaping @Sendable (ImageProgressUpdate) -> Void
    ) async throws -> ImageProcessResult {
        let startTime = Date()
        let outExt = "png"
        let reservedDestination = pathResolver.resolveUniqueOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            outputStem: outputStem,
            suffix: ImageActionPreset.removeBackground.outputSuffix,
            fileExtension: outExt,
            reserve: true
        )
        let temporaryOutURL = pathResolver.makeTemporaryOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            fileExtension: outExt,
            jobID: jobID
        )
        try? FileManager.default.removeItem(at: temporaryOutURL)

        do {
            onProgress(ImageProgressUpdate(fraction: 0.15, statusText: "Загрузка изображения…"))

            let cgImage = try await Task.detached(priority: .userInitiated) {
                try ImageInspector.loadOrientedCGImage(from: inputURL)
            }.value

            if isCancelled(jobID: jobID) || Task.isCancelled {
                cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
                clearCancelledFlag(jobID: jobID)
                throw SlimVidImageError.cancelled
            }

            onProgress(ImageProgressUpdate(fraction: 0.45, statusText: "Apple Vision выделяет объект…"))

            let maskedCGImage: CGImage = try await Task.detached(priority: .userInitiated) {
                let request = VNGenerateForegroundInstanceMaskRequest()
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                try handler.perform([request])

                guard let observation = request.results?.first,
                      !observation.allInstances.isEmpty else {
                    throw SlimVidImageError.backgroundRemovalFailed("На картинке не найден отдельный объект на переднем плане.")
                }

                let maskedBuffer = try observation.generateMaskedImage(
                    ofInstances: observation.allInstances,
                    from: handler,
                    croppedToInstancesExtent: false
                )

                let ciImage = CIImage(cvPixelBuffer: maskedBuffer)
                let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
                let context = CIContext(options: [.workingColorSpace: colorSpace, .useSoftwareRenderer: false])
                guard let outputCG = context.createCGImage(
                    ciImage,
                    from: ciImage.extent,
                    format: .RGBA8,
                    colorSpace: colorSpace
                ) else {
                    throw SlimVidImageError.backgroundRemovalFailed("Не удалось собрать итоговый прозрачный PNG.")
                }
                return outputCG
            }.value

            if isCancelled(jobID: jobID) || Task.isCancelled {
                cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
                clearCancelledFlag(jobID: jobID)
                throw SlimVidImageError.cancelled
            }

            onProgress(ImageProgressUpdate(fraction: 0.85, statusText: "Сохранение прозрачного PNG…"))
            try ImageInspector.write(cgImage: maskedCGImage, to: temporaryOutURL, type: .png)

            let finalURL = try pathResolver.finalizeOutput(
                from: temporaryOutURL,
                preferredDestination: reservedDestination,
                inputURL: inputURL,
                outputDirectory: outputDirectory,
                outputStem: outputStem,
                suffix: ImageActionPreset.removeBackground.outputSuffix,
                fileExtension: outExt
            )

            let outMeta = try ImageInspector.inspect(url: finalURL)
            let (trashed, trashWarn) = maybeTrashOriginal(
                moveOriginalToTrash: moveOriginalToTrash,
                inputURL: inputURL,
                finalURL: finalURL
            )

            let elapsed = max(0.01, Date().timeIntervalSince(startTime))
            return ImageProcessResult(
                outputURL: finalURL,
                preset: .removeBackground,
                model: nil,
                originalWidth: metadata.width,
                originalHeight: metadata.height,
                outputWidth: outMeta.width,
                outputHeight: outMeta.height,
                originalSizeBytes: metadata.fileSizeBytes > 0 ? metadata.fileSizeBytes : ImageInspector.fileSizeBytes(at: inputURL),
                outputSizeBytes: outMeta.fileSizeBytes,
                elapsedSeconds: elapsed,
                originalTrashed: trashed,
                trashWarning: trashWarn
            )
        } catch let err as SlimVidImageError {
            cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
            clearCancelledFlag(jobID: jobID)
            throw err
        } catch {
            cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
            clearCancelledFlag(jobID: jobID)
            throw SlimVidImageError.backgroundRemovalFailed(error.localizedDescription)
        }
    }

    // MARK: - 3) Smart Local Image Compression

    private func runImageCompression(
        jobID: UUID,
        inputURL: URL,
        metadata: ImageMetadata,
        ffmpegURL: URL?,
        moveOriginalToTrash: Bool,
        outputDirectory: URL?,
        outputStem: String?,
        onProgress: @escaping @Sendable (ImageProgressUpdate) -> Void
    ) async throws -> ImageProcessResult {
        let startTime = Date()
        onProgress(ImageProgressUpdate(fraction: 0.15, statusText: "Анализ изображения…"))

        let cgImage = try await Task.detached(priority: .userInitiated) {
            try ImageInspector.loadOrientedCGImage(from: inputURL)
        }.value

        if isCancelled(jobID: jobID) || Task.isCancelled {
            clearCancelledFlag(jobID: jobID)
            throw SlimVidImageError.cancelled
        }

        let hasTransparency = ImageInspector.hasRealTransparency(cgImage: cgImage)
        let origSize = metadata.fileSizeBytes > 0 ? metadata.fileSizeBytes : ImageInspector.fileSizeBytes(at: inputURL)

        let fm = FileManager.default
        let scratchDir = fm.temporaryDirectory.appendingPathComponent(".slimvid_cmp_\(jobID.uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratchDir) }

        var chosenTempURL: URL
        var chosenExt: String

        onProgress(ImageProgressUpdate(fraction: 0.5, statusText: hasTransparency ? "Сжатие PNG с прозрачностью…" : "Подбор оптимального сжатия…"))

        if hasTransparency {
            chosenExt = "png"
            let pngCandidate = scratchDir.appendingPathComponent("out.png")
            var wrote = false
            if let ffmpegURL {
                wrote = try await compressTransparentPNGWithFFmpeg(
                    jobID: jobID,
                    ffmpegURL: ffmpegURL,
                    inputURL: inputURL,
                    outputURL: pngCandidate
                )
            }
            if !wrote || ImageInspector.fileSizeBytes(at: pngCandidate) == 0 {
                try ImageInspector.write(cgImage: cgImage, to: pngCandidate, type: .png)
            }
            chosenTempURL = pngCandidate
        } else {
            let jpgCandidate = scratchDir.appendingPathComponent("out.jpg")
            try ImageInspector.write(cgImage: cgImage, to: jpgCandidate, type: .jpeg, quality: 0.82)
            var jpgSize = ImageInspector.fileSizeBytes(at: jpgCandidate)
            if origSize > 0 && Double(jpgSize) >= Double(origSize) * 0.92 {
                try ImageInspector.write(cgImage: cgImage, to: jpgCandidate, type: .jpeg, quality: 0.72)
                jpgSize = ImageInspector.fileSizeBytes(at: jpgCandidate)
            }

            // If input was a flat/minimal PNG where JPEG is actually larger, try max-compressed PNG and keep the smaller one!
            if metadata.format.lowercased() == "png", origSize > 0, jpgSize >= origSize, let ffmpegURL {
                let pngCandidate = scratchDir.appendingPathComponent("out.png")
                let wrote = try await compressTransparentPNGWithFFmpeg(
                    jobID: jobID,
                    ffmpegURL: ffmpegURL,
                    inputURL: inputURL,
                    outputURL: pngCandidate
                )
                let pngSize = ImageInspector.fileSizeBytes(at: pngCandidate)
                if wrote && pngSize > 0 && pngSize < jpgSize {
                    chosenTempURL = pngCandidate
                    chosenExt = "png"
                } else {
                    chosenTempURL = jpgCandidate
                    chosenExt = "jpg"
                }
            } else {
                chosenTempURL = jpgCandidate
                chosenExt = "jpg"
            }
        }

        let reservedDestination = pathResolver.resolveUniqueOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            outputStem: outputStem,
            suffix: ImageActionPreset.compressImage.outputSuffix,
            fileExtension: chosenExt,
            reserve: true
        )
        let temporaryOutURL = pathResolver.makeTemporaryOutputURL(
            for: inputURL,
            outputDirectory: outputDirectory,
            fileExtension: chosenExt,
            jobID: jobID
        )
        try? fm.removeItem(at: temporaryOutURL)

        do {
            try fm.copyItem(at: chosenTempURL, to: temporaryOutURL)

            if isCancelled(jobID: jobID) || Task.isCancelled {
                cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
                clearCancelledFlag(jobID: jobID)
                throw SlimVidImageError.cancelled
            }

            onProgress(ImageProgressUpdate(fraction: 0.92, statusText: "Сохранение файла…"))
            let finalURL = try pathResolver.finalizeOutput(
                from: temporaryOutURL,
                preferredDestination: reservedDestination,
                inputURL: inputURL,
                outputDirectory: outputDirectory,
                outputStem: outputStem,
                suffix: ImageActionPreset.compressImage.outputSuffix,
                fileExtension: chosenExt
            )

            let outMeta = try ImageInspector.inspect(url: finalURL)
            let (trashed, trashWarn) = maybeTrashOriginal(
                moveOriginalToTrash: moveOriginalToTrash,
                inputURL: inputURL,
                finalURL: finalURL
            )

            let elapsed = max(0.01, Date().timeIntervalSince(startTime))
            return ImageProcessResult(
                outputURL: finalURL,
                preset: .compressImage,
                model: nil,
                originalWidth: metadata.width,
                originalHeight: metadata.height,
                outputWidth: outMeta.width,
                outputHeight: outMeta.height,
                originalSizeBytes: origSize,
                outputSizeBytes: outMeta.fileSizeBytes,
                elapsedSeconds: elapsed,
                originalTrashed: trashed,
                trashWarning: trashWarn
            )
        } catch {
            cleanupFailedRun(temporaryURL: temporaryOutURL, reservedDestination: reservedDestination)
            clearCancelledFlag(jobID: jobID)
            throw error
        }
    }

    private func compressTransparentPNGWithFFmpeg(
        jobID: UUID,
        ffmpegURL: URL,
        inputURL: URL,
        outputURL: URL
    ) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            let proc = Process()
            proc.executableURL = ffmpegURL
            proc.arguments = [
                "-hide_banner", "-nostdin", "-y", "-v", "error",
                "-i", inputURL.path(percentEncoded: false),
                "-frames:v", "1",
                "-compression_level", "9",
                "-pred", "mixed",
                outputURL.path(percentEncoded: false)
            ]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            proc.standardInput = FileHandle.nullDevice

            proc.terminationHandler = { [weak self] terminated in
                self?.lock.withLock { _ = self?.activeProcesses.removeValue(forKey: jobID) }
                continuation.resume(returning: terminated.terminationStatus == 0)
            }

            let cancelledBefore: Bool = lock.withLock {
                if cancelledJobIDs.contains(jobID) { return true }
                activeProcesses[jobID] = proc
                return false
            }
            if cancelledBefore {
                continuation.resume(returning: false)
                return
            }

            do {
                try proc.run()
            } catch {
                lock.withLock { _ = activeProcesses.removeValue(forKey: jobID) }
                continuation.resume(returning: false)
            }
        }
    }

    // MARK: - Subprocess Execution & Progress Parsing

    private func runUpscalerProcess(
        jobID: UUID,
        executableURL: URL,
        arguments: [String],
        scale: Int,
        modelTitle: String,
        onProgress: @escaping @Sendable (ImageProgressUpdate) -> Void
    ) async throws -> (Int32, String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let ioQueue = DispatchQueue(label: "com.slimvid.upscaler.io.\(jobID.uuidString)")
            let buffer = UpscalerOutputBuffer(scale: scale, modelTitle: modelTitle)

            let handleChunk: @Sendable (Data) -> Void = { chunk in
                ioQueue.async {
                    let updates = buffer.ingest(chunk)
                    for u in updates {
                        onProgress(u)
                    }
                }
            }

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                else { handleChunk(data) }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                else { handleChunk(data) }
            }

            process.terminationHandler = { [weak self] terminated in
                self?.lock.withLock {
                    _ = self?.activeProcesses.removeValue(forKey: jobID)
                }
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                let errText: String = ioQueue.sync {
                    if !tailOut.isEmpty { _ = buffer.ingest(tailOut) }
                    if !tailErr.isEmpty { _ = buffer.ingest(tailErr) }
                    return buffer.fullLog
                }

                try? stdoutPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForReading.close()

                continuation.resume(returning: (terminated.terminationStatus, errText))
            }

            let cancelledBeforeStart: Bool = lock.withLock {
                if cancelledJobIDs.contains(jobID) { return true }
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
                lock.withLock { _ = activeProcesses.removeValue(forKey: jobID) }
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - Helpers

    private func maybeTrashOriginal(
        moveOriginalToTrash: Bool,
        inputURL: URL,
        finalURL: URL
    ) -> (Bool, String?) {
        guard moveOriginalToTrash else { return (false, nil) }
        guard inputURL.standardizedFileURL.path != finalURL.standardizedFileURL.path else { return (false, nil) }
        do {
            try FileManager.default.trashItem(at: inputURL, resultingItemURL: nil)
            return (true, nil)
        } catch {
            return (false, "Не удалось переместить оригинал в Корзину: \(error.localizedDescription)")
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
}

private final class UpscalerOutputBuffer: @unchecked Sendable {
    private let scale: Int
    private let modelTitle: String
    private var pendingLine = ""
    private var logLines: [String] = []
    private var lastReportedFraction: Double = 0.08

    init(scale: Int, modelTitle: String) {
        self.scale = scale
        self.modelTitle = modelTitle
    }

    var fullLog: String {
        logLines.suffix(40).joined(separator: "\n")
    }

    func ingest(_ data: Data) -> [ImageProgressUpdate] {
        guard let str = String(data: data, encoding: .utf8), !str.isEmpty else { return [] }
        let normalized = str.replacingOccurrences(of: "\r", with: "\n")
        pendingLine += normalized

        var updates: [ImageProgressUpdate] = []
        while let range = pendingLine.range(of: "\n") {
            let line = String(pendingLine[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            pendingLine = String(pendingLine[range.upperBound...])
            if !line.isEmpty {
                logLines.append(line)
                if logLines.count > 120 { logLines.removeFirst(40) }
                if let update = parseLine(line) {
                    updates.append(update)
                }
            }
        }
        return updates
    }

    private func parseLine(_ line: String) -> ImageProgressUpdate? {
        // upscayl-bin prints e.g. "0.00%", "37.50%", "100.00" or "Resizing image according to output scale"
        if line.contains("Resizing image") {
            let frac = max(lastReportedFraction, 0.94)
            lastReportedFraction = frac
            return ImageProgressUpdate(fraction: frac, statusText: "Финальная подгонка \(scale)×…")
        }

        let trimmed = line.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        if let pct = Double(trimmed), pct >= 0.0 && pct <= 100.0 {
            // Map 0..100% into 0.10..0.95 so bar visibly moves smoothly and saves room for save/finalize.
            let mapped = 0.10 + (pct / 100.0) * 0.85
            if mapped >= lastReportedFraction + 0.01 || pct >= 99.0 {
                lastReportedFraction = mapped
                let shownPct = Int(pct.rounded())
                return ImageProgressUpdate(
                    fraction: mapped,
                    statusText: "AI-апскейл \(scale)× (\(modelTitle)) · \(shownPct)%"
                )
            }
        }
        return nil
    }
}
