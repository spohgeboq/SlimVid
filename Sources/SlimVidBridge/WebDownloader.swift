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
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> DownloadOutput {
        if isCancelled(jobID: jobID) {
            clearCancelled(jobID: jobID)
            throw SlimVidError.cancelled
        }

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
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> DownloadOutput {
        let outputTemplate = stagingDirectory.appendingPathComponent("%(title).110s.%(ext)s").path(percentEncoded: false)
        var args: [String] = [
            "--no-playlist",
            "--no-color",
            "--newline",
            "--progress",
            "--progress-template", "download:SLIMVID_DL|%(progress._percent_str)s|%(progress._eta_str)s|%(progress._speed_str)s",
            "--ffmpeg-location", ffmpegBinDir.path(percentEncoded: false),
            "--merge-output-format", "mp4",
            "-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b",
            "--output", outputTemplate,
            "--print", "after_move:SLIMVID_FILE:%(filepath)s"
        ]
        if let referer, Self.isHTTPURL(referer) {
            args += ["--referer", referer]
        }
        args.append("--")
        args.append(targetURL)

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
            } else if line.contains("[Merger]") || line.contains("[Fixup") {
                onProgress(
                    DownloadProgress(fraction: 0.99, etaText: nil, speedText: nil, statusDetail: "Сборка MP4…")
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
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> DownloadOutput {
        let title = Self.sanitizeTitle(fallbackTitle)
        let outURL = stagingDirectory.appendingPathComponent("\(title).mp4")

        var args: [String] = [
            "-hide_banner", "-nostdin", "-y", "-v", "error",
            "-user_agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
        ]
        if let referer, Self.isHTTPURL(referer) {
            args += ["-headers", "Referer: \(referer)\r\n"]
        }
        args += [
            "-i", directURL,
            "-c", "copy",
            "-movflags", "+faststart",
            outURL.path(percentEncoded: false)
        ]

        onProgress(DownloadProgress(fraction: 0.1, etaText: nil, speedText: nil, statusDetail: "Загрузка потока…"))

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
