import Darwin
import Foundation
import SlimVidCore

struct DownloadProgress: Sendable {
    let fraction: Double
    let etaText: String?
    let speedText: String?
    let statusDetail: String?
}

struct DownloadOutput: Sendable {
    let fileURL: URL
    let fileName: String
    let fileSizeBytes: Int64
}

struct TimecodeSection: Sendable, Equatable {
    let ytDlpArg: String
    let startSeconds: Double?
    let endSeconds: Double?
    let fileTag: String
    let displayRange: String
}

final class WebDownloader: @unchecked Sendable {
    static let ytDlpCandidatePaths = [
        "/opt/homebrew/bin/yt-dlp",
        "/usr/local/bin/yt-dlp",
        "/opt/homebrew/opt/yt-dlp/bin/yt-dlp"
    ]

    private let lock = NSLock()
    private var activeProcesses: [UUID: Process] = [:]
    private var cancelledIDs: Set<UUID> = []

    static func locateYtDlp() -> URL? {
        let fm = FileManager.default
        for path in ytDlpCandidatePaths where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func readYtDlpVersion(at url: URL) async -> String? {
        let process = Process()
        process.executableURL = url
        process.arguments = ["--version"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return nil
            }
            return "yt-dlp \(text)"
        } catch {
            return nil
        }
    }

    func download(
        jobID: UUID,
        pageURL: String,
        referer: String?,
        pageTitle: String?,
        directVideoURLs: [String],
        stagingDirectory: URL,
        binaries: FFmpegBinaries,
        startTime: String? = nil,
        endTime: String? = nil,
        audioOnlyFormat: String? = nil,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> DownloadOutput {
        if isCancelled(jobID: jobID) {
            clearCancelled(jobID: jobID)
            throw SlimVidError.cancelled
        }

        let section = try Self.parseTimecodeSection(start: startTime, end: endTime)
        let normalizedAudioFmt: String? = {
            guard let fmt = audioOnlyFormat?.lowercased(), fmt == "mp3" || fmt == "m4a" else { return nil }
            return fmt
        }()

        let fm = FileManager.default
        try? fm.removeItem(at: stagingDirectory)
        try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let ytDlpURL = Self.locateYtDlp()
        var lastError: Error?

        // 1) Primary attempt: yt-dlp on the page URL (handles YouTube, TikTok, Instagram, X, Vimeo, Reddit, 1000+ sites).
        if let ytDlpURL {
            do {
                return try await runYtDlp(
                    jobID: jobID,
                    ytDlpURL: ytDlpURL,
                    targetURL: pageURL,
                    referer: referer ?? pageURL,
                    stagingDirectory: stagingDirectory,
                    ffmpegBinDir: binaries.ffmpegURL.deletingLastPathComponent(),
                    section: section,
                    audioOnlyFormat: normalizedAudioFmt,
                    onProgress: onProgress
                )
            } catch SlimVidError.cancelled {
                throw SlimVidError.cancelled
            } catch {
                lastError = error
            }
        }

        // 2) Fallback: try any direct <video> URLs detected on the page (first via yt-dlp, then via ffmpeg-full).
        for directURL in directVideoURLs where Self.isHTTPURL(directURL) && directURL != pageURL {
            if isCancelled(jobID: jobID) {
                clearCancelled(jobID: jobID)
                throw SlimVidError.cancelled
            }

            try? fm.removeItem(at: stagingDirectory)
            try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

            if let ytDlpURL {
                do {
                    return try await runYtDlp(
                        jobID: jobID,
                        ytDlpURL: ytDlpURL,
                        targetURL: directURL,
                        referer: referer ?? pageURL,
                        stagingDirectory: stagingDirectory,
                        ffmpegBinDir: binaries.ffmpegURL.deletingLastPathComponent(),
                        section: section,
                        audioOnlyFormat: normalizedAudioFmt,
                        onProgress: onProgress
                    )
                } catch SlimVidError.cancelled {
                    throw SlimVidError.cancelled
                } catch {
                    lastError = error
                }
            }

            do {
                return try await runFFmpegDirectDownload(
                    jobID: jobID,
                    ffmpegURL: binaries.ffmpegURL,
                    directURL: directURL,
                    referer: referer ?? pageURL,
                    fallbackTitle: pageTitle,
                    stagingDirectory: stagingDirectory,
                    section: section,
                    audioOnlyFormat: normalizedAudioFmt,
                    onProgress: onProgress
                )
            } catch SlimVidError.cancelled {
                throw SlimVidError.cancelled
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw lastError
        }
        if ytDlpURL == nil {
            throw NSError(
                domain: "SlimVidDownload",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Не найден yt-dlp. Установите через Homebrew: brew install yt-dlp"]
            )
        }
        throw NSError(
            domain: "SlimVidDownload",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "На этой странице не удалось найти доступное для скачивания видео."]
        )
    }

    func cancel(jobID: UUID) {
        let proc: Process? = lock.withLock {
            cancelledIDs.insert(jobID)
            return activeProcesses[jobID]
        }
        guard let proc, proc.isRunning else { return }
        terminateGracefully(proc)
    }

    func cancelAll() {
        let procs: [Process] = lock.withLock {
            for id in activeProcesses.keys {
                cancelledIDs.insert(id)
            }
            return Array(activeProcesses.values)
        }
        for proc in procs where proc.isRunning {
            proc.terminate()
        }
        let deadline = Date().addingTimeInterval(0.5)
        while Date() < deadline && procs.contains(where: { $0.isRunning }) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        for proc in procs where proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
    }

    static func isHTTPURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased() else {
            return false
        }
        return scheme == "http" || scheme == "https"
    }

    static func parseTimecodeSection(start rawStart: String?, end rawEnd: String?) throws -> TimecodeSection? {
        let startTrimmed = (rawStart ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let endTrimmed = (rawEnd ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !startTrimmed.isEmpty || !endTrimmed.isEmpty else {
            return nil
        }

        let startSec: Double? = startTrimmed.isEmpty ? nil : try parseSingleTimecode(startTrimmed)
        let endSec: Double? = endTrimmed.isEmpty ? nil : try parseSingleTimecode(endTrimmed)

        if let s = startSec, let e = endSec, e <= s {
            throw NSError(
                domain: "SlimVidTimecode",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Конечный таймкод должен быть больше начального (например, 01:15 — 01:45)."]
            )
        }
        if let e = endSec, e <= 0 {
            throw NSError(
                domain: "SlimVidTimecode",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Конечный таймкод должен быть больше 00:00."]
            )
        }

        // Starting from 00:00 with no end time equals the full video.
        if (startSec ?? 0) == 0 && endSec == nil {
            return nil
        }

        let startLabel = formatTimecode(startSec ?? 0)
        let endLabel = endSec.map { formatTimecode($0) }
        let ytDlpArg = "*\(startLabel)-\(endLabel ?? "inf")"
        let fileTag = "\(startLabel.replacingOccurrences(of: ":", with: "."))-\((endLabel ?? "end").replacingOccurrences(of: ":", with: "."))"
        let displayRange = "\(startLabel)–\(endLabel ?? "конец")"

        return TimecodeSection(
            ytDlpArg: ytDlpArg,
            startSeconds: startSec,
            endSeconds: endSec,
            fileTag: fileTag,
            displayRange: displayRange
        )
    }

    private static func parseSingleTimecode(_ raw: String) throws -> Double {
        let cleaned = raw
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 1 && parts.count <= 3,
              parts.allSatisfy({ !$0.isEmpty }) else {
            throw invalidTimecodeError()
        }

        let total: Double
        switch parts.count {
        case 1:
            guard let s = Double(parts[0]), s.isFinite, s >= 0 else { throw invalidTimecodeError() }
            total = s
        case 2:
            guard let m = Int(parts[0]), m >= 0,
                  let s = Double(parts[1]), s.isFinite, s >= 0, s < 60 else { throw invalidTimecodeError() }
            total = Double(m * 60) + s
        case 3:
            guard let h = Int(parts[0]), h >= 0,
                  let m = Int(parts[1]), m >= 0, m < 60,
                  let s = Double(parts[2]), s.isFinite, s >= 0, s < 60 else { throw invalidTimecodeError() }
            total = Double(h * 3600 + m * 60) + s
        default:
            throw invalidTimecodeError()
        }
        return total
    }

    private static func formatTimecode(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let whole = Int(clamped)
        let frac = clamped - Double(whole)
        let h = whole / 3600
        let m = (whole % 3600) / 60
        let s = whole % 60
        let fracSuffix = frac >= 0.05 ? String(format: ".%d", Int((frac * 10).rounded()) % 10) : ""
        if h > 0 {
            return String(format: "%02d:%02d:%02d%@", h, m, s, fracSuffix)
        }
        return String(format: "%02d:%02d%@", m, s, fracSuffix)
    }

    private static func invalidTimecodeError() -> NSError {
        NSError(
            domain: "SlimVidTimecode",
            code: 400,
            userInfo: [NSLocalizedDescriptionKey: "Неверный формат таймкода. Используйте ММ:СС или ЧЧ:ММ:СС (например, 01:15)."]
        )
    }

    static func sanitizeTitle(_ raw: String?) -> String {
        var text = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ":", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        while text.hasPrefix(".") {
            text.removeFirst()
        }
        if text.count > 110 {
            text = String(text.prefix(110)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.isEmpty ? "video" : text
    }

    // MARK: - Private runners

    private func runYtDlp(
        jobID: UUID,
        ytDlpURL: URL,
        targetURL: String,
        referer: String?,
        stagingDirectory: URL,
        ffmpegBinDir: URL,
        section: TimecodeSection?,
        audioOnlyFormat: String?,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> DownloadOutput {
        let templateName: String
        if let section {
            templateName = "%(title).92s [\(section.fileTag)].%(ext)s"
        } else {
            templateName = "%(title).110s.%(ext)s"
        }
        let outputTemplate = stagingDirectory.appendingPathComponent(templateName).path(percentEncoded: false)

        var args: [String] = [
            "--no-playlist",
            "--no-color",
            "--newline",
            "--progress",
            "--progress-template", "download:SLIMVID_DL|%(progress._percent_str)s|%(progress._eta_str)s|%(progress._speed_str)s",
            "--ffmpeg-location", ffmpegBinDir.path(percentEncoded: false)
        ]

        if let audioFmt = audioOnlyFormat {
            args += [
                "-f", "bestaudio/best",
                "-x",
                "--audio-format", audioFmt,
                "--audio-quality", "192K"
            ]
        } else {
            args += [
                "--merge-output-format", "mp4",
                "-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b"
            ]
        }

        if let section {
            args += [
                "--download-sections", section.ytDlpArg,
                "--force-keyframes-at-cuts"
            ]
        }

        args += [
            "--output", outputTemplate,
            "--print", "after_move:SLIMVID_FILE:%(filepath)s"
        ]
        if let referer, Self.isHTTPURL(referer) {
            args += ["--referer", referer]
        }
        args.append("--")
        args.append(targetURL)

        if let section {
            let modeLabel = audioOnlyFormat.map { "Вырезка \($0.uppercased()) (\(section.displayRange))…" }
                ?? "Вырезка отрезка \(section.displayRange)…"
            onProgress(DownloadProgress(fraction: 0.05, etaText: nil, speedText: nil, statusDetail: modeLabel))
        } else if let audioFmt = audioOnlyFormat {
            onProgress(DownloadProgress(fraction: 0.05, etaText: nil, speedText: nil, statusDetail: "Загрузка аудио (\(audioFmt.uppercased()))…"))
        }

        let capturedFileBox = FinalPathBox()

        let (exitCode, stderrText) = try await runProcess(
            jobID: jobID,
            executableURL: ytDlpURL,
            arguments: args
        ) { line in
            if line.hasPrefix("SLIMVID_DL|") {
                let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 4 {
                    let pctRaw = parts[1]
                        .replacingOccurrences(of: "%", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    let pctVal = Double(pctRaw) ?? 0
                    let etaRaw = parts[2].trimmingCharacters(in: .whitespaces)
                    let speedRaw = parts[3].trimmingCharacters(in: .whitespaces)
                    let etaClean = (etaRaw.isEmpty || etaRaw == "NA" || etaRaw == "Unknown") ? nil : etaRaw
                    let speedClean = (speedRaw.isEmpty || speedRaw == "NA" || speedRaw == "Unknown") ? nil : speedRaw
                    onProgress(
                        DownloadProgress(
                            fraction: min(0.99, max(0.0, pctVal / 100.0)),
                            etaText: etaClean,
                            speedText: speedClean,
                            statusDetail: nil
                        )
                    )
                }
            } else if line.hasPrefix("SLIMVID_FILE:") {
                let path = String(line.dropFirst("SLIMVID_FILE:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !path.isEmpty {
                    capturedFileBox.set(path)
                }
            } else if line.contains("[ExtractAudio]") {
                let fmt = audioOnlyFormat?.uppercased() ?? "аудио"
                onProgress(
                    DownloadProgress(fraction: 0.94, etaText: nil, speedText: nil, statusDetail: "Конвертация в \(fmt)…")
                )
            } else if line.contains("[Merger]") || line.contains("[Fixup") {
                onProgress(
                    DownloadProgress(fraction: 0.99, etaText: nil, speedText: nil, statusDetail: "Сборка файла…")
                )
            }
        }

        if isCancelled(jobID: jobID) {
            clearCancelled(jobID: jobID)
            throw SlimVidError.cancelled
        }

        guard exitCode == 0 else {
            let reason = Self.cleanYtDlpError(stderrText)
            throw NSError(
                domain: "SlimVidDownload",
                code: Int(exitCode),
                userInfo: [NSLocalizedDescriptionKey: reason]
            )
        }

        let resolvedURL: URL
        if let printed = capturedFileBox.value, FileManager.default.fileExists(atPath: printed) {
            resolvedURL = URL(fileURLWithPath: printed)
        } else if let found = Self.findDownloadedMedia(in: stagingDirectory) {
            resolvedURL = found
        } else {
            throw NSError(
                domain: "SlimVidDownload",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Скачивание завершилось, но видеофайл не найден."]
            )
        }

        let size = Self.fileSize(at: resolvedURL)
        guard size > 0 else {
            throw NSError(
                domain: "SlimVidDownload",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Скачанный файл оказался пустым."]
            )
        }

        return DownloadOutput(
            fileURL: resolvedURL,
            fileName: resolvedURL.lastPathComponent,
            fileSizeBytes: size
        )
    }

    private func runFFmpegDirectDownload(
        jobID: UUID,
        ffmpegURL: URL,
        directURL: String,
        referer: String?,
        fallbackTitle: String?,
        stagingDirectory: URL,
        section: TimecodeSection?,
        audioOnlyFormat: String?,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> DownloadOutput {
        let title = Self.sanitizeTitle(fallbackTitle)
        let tag = section.map { " [\($0.fileTag)]" } ?? ""
        let outExt = audioOnlyFormat ?? "mp4"
        let outURL = stagingDirectory.appendingPathComponent("\(title)\(tag).\(outExt)")

        var args: [String] = [
            "-hide_banner", "-nostdin", "-y", "-v", "error",
            "-user_agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
        ]
        if let referer, Self.isHTTPURL(referer) {
            args += ["-headers", "Referer: \(referer)\r\n"]
        }
        if let startSec = section?.startSeconds, startSec > 0 {
            args += ["-ss", String(format: "%.3f", startSec)]
        }
        args += ["-i", directURL]

        if let endSec = section?.endSeconds {
            let duration = max(0.1, endSec - (section?.startSeconds ?? 0))
            args += ["-t", String(format: "%.3f", duration)]
        }

        if audioOnlyFormat == "mp3" {
            args += ["-vn", "-c:a", "libmp3lame", "-b:a", "192k", "-ar", "44100", "-f", "mp3"]
        } else if audioOnlyFormat == "m4a" {
            args += ["-vn", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-f", "ipod"]
        } else if section != nil {
            args += ["-c:v", "libx264", "-preset", "fast", "-crf", "22", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        } else {
            args += ["-c", "copy", "-movflags", "+faststart"]
        }

        args.append(outURL.path(percentEncoded: false))

        let statusText = section.map { "Вырезка отрезка \($0.displayRange)…" } ?? "Загрузка потока…"
        onProgress(DownloadProgress(fraction: 0.1, etaText: nil, speedText: nil, statusDetail: statusText))

        let (exitCode, stderrText) = try await runProcess(
            jobID: jobID,
            executableURL: ffmpegURL,
            arguments: args
        ) { _ in }

        if isCancelled(jobID: jobID) {
            clearCancelled(jobID: jobID)
            throw SlimVidError.cancelled
        }

        guard exitCode == 0, Self.fileSize(at: outURL) > 0 else {
            throw SlimVidError.ffmpegFailed(code: exitCode, stderr: stderrText)
        }

        return DownloadOutput(
            fileURL: outURL,
            fileName: outURL.lastPathComponent,
            fileSizeBytes: Self.fileSize(at: outURL)
        )
    }

    private func runProcess(
        jobID: UUID,
        executableURL: URL,
        arguments: [String],
        onStdoutLine: @escaping @Sendable (String) -> Void
    ) async throws -> (Int32, String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            // Include Homebrew bins on PATH so yt-dlp finds deno/python/ffmpeg helpers seamlessly under launchd.
            var env = ProcessInfo.processInfo.environment
            let defaultPath = "/opt/homebrew/opt/ffmpeg-full/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            env["PATH"] = env["PATH"].map { "\($0):\(defaultPath)" } ?? defaultPath
            process.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let ioQueue = DispatchQueue(label: "com.slimvid.dl.io.\(jobID.uuidString)")
            let lineBuf = LineBuffer()
            let errBuf = ErrorDataBox(maxBytes: 16_384)

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    ioQueue.async {
                        for line in lineBuf.append(chunk) {
                            onStdoutLine(line)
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
                        errBuf.append(chunk)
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

                let errStr: String = ioQueue.sync {
                    if !tailOut.isEmpty {
                        for line in lineBuf.append(tailOut) {
                            onStdoutLine(line)
                        }
                    }
                    if let rem = lineBuf.flush() {
                        onStdoutLine(rem)
                    }
                    if !tailErr.isEmpty {
                        errBuf.append(tailErr)
                    }
                    return errBuf.stringValue
                }

                try? stdoutPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForReading.close()

                continuation.resume(returning: (terminated.terminationStatus, errStr))
            }

            let cancelledEarly: Bool = lock.withLock {
                if cancelledIDs.contains(jobID) { return true }
                activeProcesses[jobID] = process
                return false
            }

            if cancelledEarly {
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

    private func terminateGracefully(_ process: Process) {
        let pid = process.processIdentifier
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            if process.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    private func isCancelled(jobID: UUID) -> Bool {
        lock.withLock { cancelledIDs.contains(jobID) }
    }

    private func clearCancelled(jobID: UUID) {
        lock.withLock { _ = cancelledIDs.remove(jobID) }
    }

    private static func findDownloadedMedia(in dir: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let media = items.filter { url in
            let ext = url.pathExtension.lowercased()
            return ext != "part" && ext != "ytdl" && ext != "tmp" && !ext.isEmpty
        }
        return media.sorted { fileSize(at: $0) > fileSize(at: $1) }.first
    }

    private static func fileSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func cleanYtDlpError(_ stderr: String) -> String {
        let lines = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let errLine = lines.last(where: { $0.hasPrefix("ERROR:") }) {
            let trimmed = errLine.replacingOccurrences(of: "ERROR:", with: "").trimmingCharacters(in: .whitespaces)
            if trimmed.localizedCaseInsensitiveContains("Unsupported URL") || trimmed.localizedCaseInsensitiveContains("No video formats found") {
                return "На этой странице не найдено поддерживаемое видео."
            }
            if trimmed.localizedCaseInsensitiveContains("DRM") {
                return "Это видео защищено DRM — его нельзя скачать."
            }
            if trimmed.localizedCaseInsensitiveContains("login required")
                || trimmed.localizedCaseInsensitiveContains("Sign in to confirm")
                || trimmed.localizedCaseInsensitiveContains("cookies") {
                return "Сайт требует авторизацию для этого видео (приватный пост или проверка аккаунта)."
            }
            return trimmed
        }
        return lines.last ?? "Не удалось скачать видео с сайта."
    }
}

private final class FinalPathBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?
    func set(_ path: String) { lock.withLock { _value = path } }
    var value: String? { lock.withLock { _value } }
}

private final class LineBuffer: @unchecked Sendable {
    private var buffer = ""
    func append(_ data: Data) -> [String] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        buffer.append(text)
        var lines: [String] = []
        while let idx = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(buffer[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(...idx)
            if !line.isEmpty { lines.append(line) }
        }
        return lines
    }
    func flush() -> String? {
        let rem = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        return rem.isEmpty ? nil : rem
    }
}

private final class ErrorDataBox: @unchecked Sendable {
    private let maxBytes: Int
    private var data = Data()
    init(maxBytes: Int) { self.maxBytes = maxBytes }
    func append(_ chunk: Data) {
        data.append(chunk)
        if data.count > maxBytes { data.removeFirst(data.count - maxBytes) }
    }
    var stringValue: String { String(data: data, encoding: .utf8) ?? "" }
}
