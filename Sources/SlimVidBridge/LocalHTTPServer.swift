import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SlimVidCore
import UniformTypeIdentifiers

final class LocalHTTPServer: @unchecked Sendable {
    let port: UInt16
    private let authToken: String
    private let state: BridgeState
    private let acceptQueue = DispatchQueue(label: "com.slimvid.bridge.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "com.slimvid.bridge.clients", qos: .userInitiated, attributes: .concurrent)

    private var serverFD: Int32 = -1
    private var isStopped = false

    init(port: UInt16, authToken: String, state: BridgeState) {
        self.port = port
        self.authToken = authToken
        self.state = state
    }

    func start() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        guard Darwin.listen(fd, 64) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        self.serverFD = fd

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        isStopped = true
        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
    }

    private func acceptLoop() {
        while !isStopped && serverFD >= 0 {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(serverFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                if isStopped { break }
                usleep(20_000)
                continue
            }

            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        var keepOpenForSSE = false
        defer {
            if !keepOpenForSSE {
                Darwin.close(fd)
            }
        }

        guard let parsed = readHTTPRequestHeaders(fd: fd) else {
            return
        }

        let origin = parsed.headers["origin"]

        // Strict origin gate: allow only chrome-extension:// origins (or no Origin for local CLI verification).
        if let origin, !origin.hasPrefix("chrome-extension://") {
            sendJSON(
                fd: fd,
                status: 403,
                statusText: "Forbidden",
                body: #"{"error":"Forbidden origin"}"#,
                corsOrigin: nil
            )
            return
        }

        let corsOrigin = origin

        if parsed.method == "OPTIONS" {
            sendEmpty(fd: fd, status: 204, statusText: "No Content", corsOrigin: corsOrigin)
            return
        }

        let providedToken = parsed.headers["x-slimvid-token"] ?? parsed.query["token"] ?? ""
        guard constantTimeEquals(providedToken, authToken) else {
            sendJSON(
                fd: fd,
                status: 401,
                statusText: "Unauthorized",
                body: #"{"error":"Unauthorized"}"#,
                corsOrigin: corsOrigin
            )
            return
        }

        // Route requests
        switch (parsed.method, parsed.path) {
        case ("GET", "/api/health"):
            sendJSON(fd: fd, status: 200, statusText: "OK", encodable: state.healthDTO(), corsOrigin: corsOrigin)

        case ("GET", "/api/jobs"):
            sendJSON(fd: fd, status: 200, statusText: "OK", encodable: state.allJobDTOs(), corsOrigin: corsOrigin)

        case ("GET", "/api/events"):
            var headers = "HTTP/1.1 200 OK\r\n"
            headers += "Content-Type: text/event-stream; charset=utf-8\r\n"
            headers += "Cache-Control: no-cache, no-transform\r\n"
            headers += "Connection: keep-alive\r\n"
            headers += "X-Accel-Buffering: no\r\n"
            if let corsOrigin {
                headers += "Access-Control-Allow-Origin: \(corsOrigin)\r\n"
                headers += "Vary: Origin\r\n"
            }
            headers += "\r\n"
            if writeAll(fd: fd, data: Data(headers.utf8)) {
                keepOpenForSSE = true
                state.sseHub.addClient(fd: fd, initialSnapshotJSON: state.snapshotJSON())
            }

        case ("POST", "/api/compress"):
            handleUploadAndCompress(fd: fd, request: parsed, corsOrigin: corsOrigin)

        case ("POST", "/api/image/process"):
            handleUploadAndProcessImage(fd: fd, request: parsed, corsOrigin: corsOrigin)

        case ("POST", "/api/image/process-url"):
            handleWebImageProcess(fd: fd, request: parsed, corsOrigin: corsOrigin)

        case ("POST", "/api/download"):
            handleWebDownload(fd: fd, request: parsed, corsOrigin: corsOrigin)

        case ("POST", "/api/settings"):
            handleSettingsUpdate(fd: fd, request: parsed, corsOrigin: corsOrigin)

        case ("POST", "/api/pick-files"):
            handlePickLocalFiles(fd: fd, request: parsed, corsOrigin: corsOrigin)

        case ("POST", "/api/upload/init"):
            handleChunkedUploadInit(fd: fd, request: parsed, corsOrigin: corsOrigin)

        case ("POST", "/api/jobs/clear"):
            state.clearFinishedJobs()
            sendJSON(fd: fd, status: 200, statusText: "OK", body: #"{"ok":true}"#, corsOrigin: corsOrigin)

        default:
            if parsed.path.hasPrefix("/api/upload/") {
                handleChunkedUploadRoute(fd: fd, request: parsed, corsOrigin: corsOrigin)
            } else {
                handleJobActionRoute(fd: fd, request: parsed, corsOrigin: corsOrigin)
            }
        }
    }

    // MARK: - Web Video Download

    private func handleWebDownload(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        guard let bodyData = readBoundedBody(fd: fd, request: request, maxBytes: 1_048_576),
              let payload = try? JSONDecoder().decode(DownloadRequestDTO.self, from: bodyData) else {
            sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: #"{"error":"Некорректный запрос скачивания"}"#, corsOrigin: corsOrigin)
            return
        }

        do {
            let dto = try state.enqueueWebDownload(request: payload)
            let rangeLog = [payload.startTime, payload.endTime].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "-")
            fputs("[SlimVidBridge] POST /api/download -> 202 id=\(dto.id) url=\(payload.url) preset=\(payload.preset ?? "balanced") section=\(rangeLog.isEmpty ? "full" : rangeLog) autoCompress=\(payload.autoCompress ?? false)\n", stderr)
            fflush(stderr)
            sendJSON(fd: fd, status: 202, statusText: "Accepted", encodable: dto, corsOrigin: corsOrigin)
        } catch {
            fputs("[SlimVidBridge] POST /api/download -> 400 error=\(error.localizedDescription)\n", stderr)
            fflush(stderr)
            sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
        }
    }

    private func handleSettingsUpdate(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        guard let bodyData = readBoundedBody(fd: fd, request: request, maxBytes: 65_536),
              let dto = try? JSONDecoder().decode(BridgeSettingsDTO.self, from: bodyData) else {
            sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: #"{"error":"Invalid settings payload"}"#, corsOrigin: corsOrigin)
            return
        }
        let updated = state.updateSettings(dto)
        sendJSON(fd: fd, status: 200, statusText: "OK", encodable: updated, corsOrigin: corsOrigin)
    }

    private func handlePickLocalFiles(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        let bodyData = readBoundedBody(fd: fd, request: request, maxBytes: 65_536)
        let reqDTO = bodyData.flatMap { try? JSONDecoder().decode(PickFilesRequestDTO.self, from: $0) }
        let mode = (reqDTO?.mode == "image") ? "image" : "video"

        // Respond immediately and run macOS NSOpenPanel asynchronously so Chrome popup doesn't block or time out.
        sendJSON(fd: fd, status: 202, statusText: "Accepted", body: #"{"ok":true}"#, corsOrigin: corsOrigin)

        if mode == "image" {
            let imagePreset = ImageActionPreset(rawValue: reqDTO?.preset ?? "") ?? .upscale2x
            let imageModel = UpscaleModel(rawValue: reqDTO?.model ?? "") ?? .photo
            DispatchQueue.global(qos: .userInitiated).async { [state] in
                let urls = MacOSActions.pickLocalFiles(mode: "image")
                guard !urls.isEmpty else { return }
                _ = try? state.enqueueLocalImagesFromDisk(urls: urls, preset: imagePreset, model: imageModel)
            }
        } else {
            let preset = CompressionPreset(rawValue: reqDTO?.preset ?? "") ?? .balanced
            DispatchQueue.global(qos: .userInitiated).async { [state] in
                let urls = MacOSActions.pickLocalFiles(mode: "video")
                guard !urls.isEmpty else { return }
                _ = try? state.enqueueLocalFilesFromDisk(urls: urls, preset: preset)
            }
        }
    }

    // MARK: - Image Processing Endpoints

    private func handleWebImageProcess(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        guard let bodyData = readBoundedBody(fd: fd, request: request, maxBytes: 1_048_576),
              let payload = try? JSONDecoder().decode(ImageURLRequestDTO.self, from: bodyData) else {
            sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: #"{"error":"Некорректный запрос обработки фото"}"#, corsOrigin: corsOrigin)
            return
        }

        do {
            let dto = try state.enqueueWebImage(request: payload)
            fputs("[SlimVidBridge] POST /api/image/process-url -> 202 id=\(dto.id) preset=\(payload.preset ?? "upscale2x") model=\(payload.model ?? "photo") url=\(payload.url)\n", stderr)
            fflush(stderr)
            sendJSON(fd: fd, status: 202, statusText: "Accepted", encodable: dto, corsOrigin: corsOrigin)
        } catch {
            sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
        }
    }

    private func handleUploadAndProcessImage(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        guard let lengthStr = request.headers["content-length"],
              let contentLength = Int64(lengthStr),
              contentLength > 0 else {
            sendJSON(fd: fd, status: 411, statusText: "Length Required", body: #"{"error":"Отсутствует Content-Length или пустой файл"}"#, corsOrigin: corsOrigin)
            return
        }

        let maxUploadBytes: Int64 = 200 * 1024 * 1024
        guard contentLength <= maxUploadBytes else {
            sendJSON(fd: fd, status: 413, statusText: "Payload Too Large", body: #"{"error":"Файл изображения слишком большой (> 200 МБ)"}"#, corsOrigin: corsOrigin)
            return
        }

        let rawFileName = request.headers["x-file-name"]?.removingPercentEncoding ?? "image.png"
        let safeFileName = sanitizeFileName(rawFileName)
        let ext = (safeFileName as NSString).pathExtension.lowercased()
        let finalSafeName: String
        if SupportedImageFormats.isSupportedExtension(ext) {
            finalSafeName = safeFileName
        } else if ext.isEmpty {
            finalSafeName = "\(safeFileName).png"
        } else {
            sendJSON(
                fd: fd,
                status: 400,
                statusText: "Bad Request",
                body: #"{"error":"Неподдерживаемый формат фото. Используйте PNG, JPG, WEBP, HEIC, TIFF или BMP."}"#,
                corsOrigin: corsOrigin
            )
            return
        }

        let preset = ImageActionPreset(rawValue: request.headers["x-image-preset"] ?? "") ?? .upscale2x
        let model = UpscaleModel(rawValue: request.headers["x-image-model"] ?? "") ?? .photo

        if request.headers["expect"]?.lowercased() == "100-continue" {
            _ = writeAll(fd: fd, data: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }

        let jobID = UUID()
        try? FileManager.default.createDirectory(at: state.uploadsDirectory, withIntermediateDirectories: true)
        let tempUploadURL = state.uploadsDirectory.appendingPathComponent("\(jobID.uuidString)_\(finalSafeName)")

        guard FileManager.default.createFile(atPath: tempUploadURL.path(percentEncoded: false), contents: nil),
              let handle = try? FileHandle(forWritingTo: tempUploadURL) else {
            sendJSON(fd: fd, status: 500, statusText: "Internal Server Error", body: #"{"error":"Не удалось создать временный файл"}"#, corsOrigin: corsOrigin)
            return
        }

        var remaining = contentLength
        var writeFailed = false

        if !request.initialBody.isEmpty {
            let sliceCount = Int(min(Int64(request.initialBody.count), remaining))
            do {
                try handle.write(contentsOf: request.initialBody.prefix(sliceCount))
                remaining -= Int64(sliceCount)
            } catch {
                writeFailed = true
            }
        }

        let chunkSize = 262_144
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        while remaining > 0 && !writeFailed {
            let toRead = Int(min(Int64(chunkSize), remaining))
            let n = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if n < 0 {
                if errno == EINTR { continue }
                writeFailed = true
                break
            }
            if n == 0 {
                writeFailed = true
                break
            }
            do {
                try handle.write(contentsOf: buffer[0..<n])
                remaining -= Int64(n)
            } catch {
                writeFailed = true
                break
            }
        }

        try? handle.close()

        guard !writeFailed && remaining == 0 else {
            try? FileManager.default.removeItem(at: tempUploadURL)
            sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: #"{"error":"Загрузка изображения была прервана"}"#, corsOrigin: corsOrigin)
            return
        }

        do {
            let dto = try state.enqueueUploadedImage(
                jobID: jobID,
                originalFileName: finalSafeName,
                uploadTempURL: tempUploadURL,
                preset: preset,
                model: model
            )
            sendJSON(fd: fd, status: 202, statusText: "Accepted", encodable: dto, corsOrigin: corsOrigin)
        } catch {
            try? FileManager.default.removeItem(at: tempUploadURL)
            sendJSON(fd: fd, status: 503, statusText: "Service Unavailable", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
        }
    }

    // MARK: - Chunked Upload Endpoints (Variant A)

    private func handleChunkedUploadInit(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        let rawFileName = request.headers["x-file-name"]?.removingPercentEncoding ?? "video.mov"
        let safeFileName = sanitizeFileName(rawFileName)
        let ext = (safeFileName as NSString).pathExtension.lowercased()
        guard SupportedVideoFormats.extensions.contains(ext) else {
            sendJSON(
                fd: fd,
                status: 400,
                statusText: "Bad Request",
                body: #"{"error":"Неподдерживаемый формат видео"}"#,
                corsOrigin: corsOrigin
            )
            return
        }

        let preset = CompressionPreset(rawValue: request.headers["x-preset"] ?? "") ?? .balanced
        let kind = request.headers["x-job-kind"] == "intercept" ? "intercept" : "compress"
        let saveToDownloads = request.headers["x-save-to-downloads"]?.lowercased() != "false"

        do {
            let uploadID = try state.startChunkedUpload(
                fileName: safeFileName,
                preset: preset,
                kind: kind,
                saveToDownloads: saveToDownloads
            )
            sendJSON(fd: fd, status: 200, statusText: "OK", body: #"{"uploadId":"\#(uploadID.uuidString)"}"#, corsOrigin: corsOrigin)
        } catch {
            sendJSON(fd: fd, status: 500, statusText: "Internal Server Error", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
        }
    }

    private func handleChunkedUploadRoute(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        let prefix = "/api/upload/"
        let remainder = String(request.path.dropFirst(prefix.count))
        let parts = remainder.split(separator: "/").map(String.init)

        guard let idStr = parts.first, let uploadID = UUID(uuidString: idStr) else {
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Invalid upload ID"}"#, corsOrigin: corsOrigin)
            return
        }

        if request.method == "DELETE", parts.count == 1 {
            state.abortChunkedUpload(uploadID: uploadID)
            sendJSON(fd: fd, status: 200, statusText: "OK", body: #"{"ok":true}"#, corsOrigin: corsOrigin)
            return
        }

        guard request.method == "POST", parts.count == 2 else {
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Not found"}"#, corsOrigin: corsOrigin)
            return
        }

        switch parts[1] {
        case "chunk":
            guard let chunkData = readBoundedBody(fd: fd, request: request, maxBytes: 32 * 1024 * 1024) else {
                sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: #"{"error":"Не удалось прочитать фрагмент файла"}"#, corsOrigin: corsOrigin)
                return
            }
            do {
                try state.appendChunk(uploadID: uploadID, data: chunkData)
                sendJSON(fd: fd, status: 200, statusText: "OK", body: #"{"ok":true}"#, corsOrigin: corsOrigin)
            } catch {
                sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
            }

        case "finish":
            do {
                let dto = try state.finishChunkedUpload(uploadID: uploadID)
                sendJSON(fd: fd, status: 202, statusText: "Accepted", encodable: dto, corsOrigin: corsOrigin)
            } catch {
                sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
            }

        default:
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Unknown upload action"}"#, corsOrigin: corsOrigin)
        }
    }

    // MARK: - Job Actions

    private func handleJobActionRoute(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        let prefix = "/api/jobs/"
        guard request.path.hasPrefix(prefix) else {
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Not found"}"#, corsOrigin: corsOrigin)
            return
        }
        let remainder = String(request.path.dropFirst(prefix.count))
        let parts = remainder.split(separator: "/").map(String.init)

        if request.method == "GET", parts.count == 1 {
            if let dto = state.jobDTO(idString: parts[0]) {
                sendJSON(fd: fd, status: 200, statusText: "OK", encodable: dto, corsOrigin: corsOrigin)
            } else {
                sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Job not found"}"#, corsOrigin: corsOrigin)
            }
            return
        }

        if request.method == "DELETE", parts.count == 1 {
            let ok = state.removeJob(idString: parts[0])
            sendJSON(fd: fd, status: ok ? 200 : 404, statusText: ok ? "OK" : "Not Found", body: ok ? #"{"ok":true}"# : #"{"error":"Job not found"}"#, corsOrigin: corsOrigin)
            return
        }

        if request.method == "GET", parts.count == 2, parts[1] == "download" {
            handleJobFileDownload(fd: fd, jobID: parts[0], request: request, corsOrigin: corsOrigin)
            return
        }

        if request.method == "GET", parts.count == 2, parts[1] == "preview" {
            if let url = state.outputURL(forJobID: parts[0]) {
                streamStaticFile(fd: fd, url: url, corsOrigin: corsOrigin)
            } else {
                sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Превью не найдено"}"#, corsOrigin: corsOrigin)
            }
            return
        }

        if request.method == "GET", parts.count == 2, parts[1] == "original" {
            if let url = state.originalCompareURL(forJobID: parts[0]) {
                streamStaticFile(fd: fd, url: url, corsOrigin: corsOrigin)
            } else {
                sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Оригинал не найден"}"#, corsOrigin: corsOrigin)
            }
            return
        }

        guard request.method == "POST", parts.count == 2 else {
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Not found"}"#, corsOrigin: corsOrigin)
            return
        }

        let jobID = parts[0]
        let action = parts[1]

        switch action {
        case "cancel":
            if let dto = state.cancelJob(idString: jobID) {
                sendJSON(fd: fd, status: 200, statusText: "OK", encodable: dto, corsOrigin: corsOrigin)
            } else {
                sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Job not found"}"#, corsOrigin: corsOrigin)
            }

        case "compress":
            let bodyData = readBoundedBody(fd: fd, request: request, maxBytes: 65_536)
            let reqDTO = bodyData.flatMap { try? JSONDecoder().decode(CompressDownloadedRequestDTO.self, from: $0) }
            let preset = CompressionPreset(rawValue: reqDTO?.preset ?? "") ?? .balanced
            do {
                let dto = try state.compressDownloadedJob(idString: jobID, preset: preset)
                sendJSON(fd: fd, status: 202, statusText: "Accepted", encodable: dto, corsOrigin: corsOrigin)
            } catch {
                sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
            }

        case "copy":
            guard let url = state.outputURL(forJobID: jobID),
                  FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Готовый файл не найден"}"#, corsOrigin: corsOrigin)
                return
            }
            let copied = MacOSActions.copyFileToPasteboard(url: url)
            if copied {
                sendJSON(fd: fd, status: 200, statusText: "OK", body: #"{"ok":true}"#, corsOrigin: corsOrigin)
            } else {
                sendJSON(fd: fd, status: 500, statusText: "Internal Server Error", body: #"{"error":"Не удалось скопировать файл"}"#, corsOrigin: corsOrigin)
            }

        case "reveal":
            guard let url = state.outputURL(forJobID: jobID),
                  FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Готовый файл не найден"}"#, corsOrigin: corsOrigin)
                return
            }
            MacOSActions.revealInFinder(url: url)
            sendJSON(fd: fd, status: 200, statusText: "OK", body: #"{"ok":true}"#, corsOrigin: corsOrigin)

        default:
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Unknown action"}"#, corsOrigin: corsOrigin)
        }
    }

    private func handleJobFileDownload(fd: Int32, jobID: String, request: ParsedHTTPRequest, corsOrigin: String?) {
        guard let url = state.outputURL(forJobID: jobID),
              FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              let totalSize = (attrs[.size] as? NSNumber)?.int64Value,
              totalSize > 0,
              let handle = try? FileHandle(forReadingFrom: url) else {
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Готовый файл не найден"}"#, corsOrigin: corsOrigin)
            return
        }
        defer { try? handle.close() }

        var startByte: Int64 = 0
        var endByte: Int64 = totalSize - 1
        var isRange = false

        if let rangeHeader = request.headers["range"], rangeHeader.hasPrefix("bytes=") {
            let spec = String(rangeHeader.dropFirst("bytes=".count))
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count == 2 {
                if let s = Int64(bounds[0]) {
                    startByte = max(0, min(s, totalSize - 1))
                    if let e = Int64(bounds[1]) {
                        endByte = max(startByte, min(e, totalSize - 1))
                    } else {
                        endByte = totalSize - 1
                    }
                    isRange = true
                }
            }
        }

        let length = endByte - startByte + 1
        let statusLine = isRange ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        let encodedName = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "video_compressed.mp4"
        let contentType = Self.mimeType(for: url)

        var header = statusLine
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(length)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "X-Total-Size: \(totalSize)\r\n"
        header += "X-Output-File-Name: \(encodedName)\r\n"
        if isRange {
            header += "Content-Range: bytes \(startByte)-\(endByte)/\(totalSize)\r\n"
        }
        header += "Connection: close\r\n"
        if let corsOrigin {
            header += "Access-Control-Allow-Origin: \(corsOrigin)\r\n"
            header += "Access-Control-Expose-Headers: X-Total-Size, X-Output-File-Name, Content-Range\r\n"
            header += "Vary: Origin\r\n"
        }
        header += "\r\n"

        guard writeAll(fd: fd, data: Data(header.utf8)) else { return }

        do {
            try handle.seek(toOffset: UInt64(startByte))
            var remaining = length
            while remaining > 0 {
                let toRead = Int(min(Int64(262_144), remaining))
                guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else { break }
                if !writeAll(fd: fd, data: chunk) { break }
                remaining -= Int64(chunk.count)
            }
        } catch {}
    }

    // MARK: - Single-Request Stream Upload (/api/compress)

    private func handleUploadAndCompress(fd: Int32, request: ParsedHTTPRequest, corsOrigin: String?) {
        guard let lengthStr = request.headers["content-length"],
              let contentLength = Int64(lengthStr),
              contentLength > 0 else {
            sendJSON(fd: fd, status: 411, statusText: "Length Required", body: #"{"error":"Отсутствует Content-Length или пустой файл"}"#, corsOrigin: corsOrigin)
            return
        }

        let maxUploadBytes: Int64 = 20 * 1024 * 1024 * 1024
        guard contentLength <= maxUploadBytes else {
            sendJSON(fd: fd, status: 413, statusText: "Payload Too Large", body: #"{"error":"Файл слишком большой"}"#, corsOrigin: corsOrigin)
            return
        }

        let rawFileName = request.headers["x-file-name"]?.removingPercentEncoding ?? "video.mov"
        let safeFileName = sanitizeFileName(rawFileName)
        let ext = (safeFileName as NSString).pathExtension.lowercased()
        guard SupportedVideoFormats.extensions.contains(ext) else {
            sendJSON(
                fd: fd,
                status: 400,
                statusText: "Bad Request",
                body: #"{"error":"Неподдерживаемый формат. Используйте .mov, .mp4, .m4v, .mkv или .webm"}"#,
                corsOrigin: corsOrigin
            )
            return
        }

        let presetRaw = request.headers["x-preset"] ?? CompressionPreset.balanced.rawValue
        let preset = CompressionPreset(rawValue: presetRaw) ?? .balanced

        if request.headers["expect"]?.lowercased() == "100-continue" {
            _ = writeAll(fd: fd, data: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }

        let jobID = UUID()
        try? FileManager.default.createDirectory(at: state.uploadsDirectory, withIntermediateDirectories: true)
        let tempUploadURL = state.uploadsDirectory.appendingPathComponent("\(jobID.uuidString)_\(safeFileName)")

        guard FileManager.default.createFile(atPath: tempUploadURL.path(percentEncoded: false), contents: nil),
              let handle = try? FileHandle(forWritingTo: tempUploadURL) else {
            sendJSON(fd: fd, status: 500, statusText: "Internal Server Error", body: #"{"error":"Не удалось создать временный файл"}"#, corsOrigin: corsOrigin)
            return
        }

        var remaining = contentLength
        var writeFailed = false

        if !request.initialBody.isEmpty {
            let sliceCount = Int(min(Int64(request.initialBody.count), remaining))
            do {
                try handle.write(contentsOf: request.initialBody.prefix(sliceCount))
                remaining -= Int64(sliceCount)
            } catch {
                writeFailed = true
            }
        }

        let chunkSize = 262_144
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        while remaining > 0 && !writeFailed {
            let toRead = Int(min(Int64(chunkSize), remaining))
            let n = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if n < 0 {
                if errno == EINTR { continue }
                writeFailed = true
                break
            }
            if n == 0 {
                writeFailed = true
                break
            }
            do {
                try handle.write(contentsOf: buffer[0..<n])
                remaining -= Int64(n)
            } catch {
                writeFailed = true
                break
            }
        }

        try? handle.close()

        guard !writeFailed && remaining == 0 else {
            try? FileManager.default.removeItem(at: tempUploadURL)
            sendJSON(fd: fd, status: 400, statusText: "Bad Request", body: #"{"error":"Загрузка файла была прервана"}"#, corsOrigin: corsOrigin)
            return
        }

        do {
            let dto = try state.enqueueUploadedFile(
                jobID: jobID,
                originalFileName: safeFileName,
                uploadTempURL: tempUploadURL,
                preset: preset
            )
            sendJSON(fd: fd, status: 202, statusText: "Accepted", encodable: dto, corsOrigin: corsOrigin)
        } catch {
            try? FileManager.default.removeItem(at: tempUploadURL)
            sendJSON(fd: fd, status: 503, statusText: "Service Unavailable", body: errorJSON(error.localizedDescription), corsOrigin: corsOrigin)
        }
    }

    // MARK: - HTTP Parsing & Response Helpers

    private struct ParsedHTTPRequest {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let initialBody: Data
    }

    private func readBoundedBody(fd: Int32, request: ParsedHTTPRequest, maxBytes: Int) -> Data? {
        let contentLength = Int(request.headers["content-length"] ?? "0") ?? 0
        if contentLength == 0 {
            return Data()
        }
        guard contentLength > 0, contentLength <= maxBytes else { return nil }

        if request.headers["expect"]?.lowercased() == "100-continue" {
            _ = writeAll(fd: fd, data: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
        }

        var result = Data(capacity: contentLength)
        if !request.initialBody.isEmpty {
            let take = min(request.initialBody.count, contentLength)
            result.append(request.initialBody.prefix(take))
        }

        var buffer = [UInt8](repeating: 0, count: 65_536)
        while result.count < contentLength {
            let toRead = min(buffer.count, contentLength - result.count)
            let n = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, toRead)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 {
                return nil
            }
            result.append(buffer, count: n)
        }
        return result
    }

    private func readHTTPRequestHeaders(fd: Int32) -> ParsedHTTPRequest? {
        let delimiter = Data([13, 10, 13, 10])
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        let maxHeaderBytes = 65_536

        var delimiterRange: Range<Data.Index>?
        while delimiterRange == nil {
            let n = chunk.withUnsafeMutableBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.read(fd, base, rawBuf.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 {
                return nil
            }
            buffer.append(chunk, count: n)
            delimiterRange = buffer.range(of: delimiter)
            if buffer.count > maxHeaderBytes && delimiterRange == nil {
                return nil
            }
        }

        guard let range = delimiterRange else { return nil }
        let headerData = buffer[..<range.lowerBound]
        let initialBody = Data(buffer[range.upperBound...])

        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }

        let requestParts = requestLine.split(separator: " ", maxSplits: 2)
        guard requestParts.count >= 2 else { return nil }

        let method = String(requestParts[0]).uppercased()
        let rawTarget = String(requestParts[1])

        let path: String
        var query: [String: String] = [:]
        if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
            let queryStr = String(rawTarget[rawTarget.index(after: qIdx)...])
            for pair in queryStr.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                    let v = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                    query[k] = v
                }
            }
        } else {
            path = rawTarget
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        return ParsedHTTPRequest(
            method: method,
            path: path,
            query: query,
            headers: headers,
            initialBody: initialBody
        )
    }

    private func sanitizeFileName(_ raw: String) -> String {
        var name = (raw as NSString).lastPathComponent
        name = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        return name.isEmpty ? "video.mov" : name
    }

    private func errorJSON(_ message: String) -> String {
        let dict = ["error": message]
        if let data = try? JSONEncoder().encode(dict),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return #"{"error":"Ошибка"}"#
    }

    private func sendJSON<T: Encodable>(fd: Int32, status: Int, statusText: String, encodable: T, corsOrigin: String?) {
        let encoder = JSONEncoder()
        let bodyData = (try? encoder.encode(encodable)) ?? Data("{}".utf8)
        sendRawResponse(fd: fd, status: status, statusText: statusText, contentType: "application/json; charset=utf-8", body: bodyData, corsOrigin: corsOrigin)
    }

    private func sendJSON(fd: Int32, status: Int, statusText: String, body: String, corsOrigin: String?) {
        sendRawResponse(fd: fd, status: status, statusText: statusText, contentType: "application/json; charset=utf-8", body: Data(body.utf8), corsOrigin: corsOrigin)
    }

    private func sendEmpty(fd: Int32, status: Int, statusText: String, corsOrigin: String?) {
        sendRawResponse(fd: fd, status: status, statusText: statusText, contentType: nil, body: Data(), corsOrigin: corsOrigin)
    }

    private func sendRawResponse(
        fd: Int32,
        status: Int,
        statusText: String,
        contentType: String?,
        body: Data,
        corsOrigin: String?
    ) {
        var header = "HTTP/1.1 \(status) \(statusText)\r\n"
        if let contentType {
            header += "Content-Type: \(contentType)\r\n"
        }
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        if let corsOrigin {
            header += "Access-Control-Allow-Origin: \(corsOrigin)\r\n"
            header += "Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS\r\n"
            header += "Access-Control-Allow-Headers: Content-Type, X-SlimVid-Token, X-File-Name, X-Preset, X-Image-Preset, X-Image-Model, X-Job-Kind, X-Save-To-Downloads, Range\r\n"
            header += "Access-Control-Expose-Headers: X-Total-Size, X-Output-File-Name, Content-Range\r\n"
            header += "Access-Control-Max-Age: 86400\r\n"
            header += "Vary: Origin\r\n"
        }
        header += "\r\n"

        var packet = Data(header.utf8)
        packet.append(body)
        _ = writeAll(fd: fd, data: packet)
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "heic", "heif": return "image/heic"
        case "avif": return "image/avif"
        case "bmp": return "image/bmp"
        case "tiff", "tif": return "image/tiff"
        default: return "video/mp4"
        }
    }

    private func streamStaticFile(fd: Int32, url: URL, corsOrigin: String?) {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Файл не найден"}"#, corsOrigin: corsOrigin)
            return
        }

        // Browser <img> cannot render HEIC/TIFF directly; convert on-the-fly to JPEG for crisp Before/After preview!
        let ext = url.pathExtension.lowercased()
        if ["heic", "heif", "tiff", "tif"].contains(ext),
           let cgImage = try? ImageInspector.loadOrientedCGImage(from: url),
           let jpegData = Self.encodeBrowserJPEG(cgImage: cgImage) {
            sendRawResponse(
                fd: fd,
                status: 200,
                statusText: "OK",
                contentType: "image/jpeg",
                body: jpegData,
                corsOrigin: corsOrigin
            )
            return
        }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let totalSize = (attrs[.size] as? NSNumber)?.int64Value,
              totalSize > 0,
              let handle = try? FileHandle(forReadingFrom: url) else {
            sendJSON(fd: fd, status: 404, statusText: "Not Found", body: #"{"error":"Файл не найден"}"#, corsOrigin: corsOrigin)
            return
        }
        defer { try? handle.close() }

        let contentType = Self.mimeType(for: url)
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(totalSize)\r\n"
        header += "Cache-Control: private, max-age=3600\r\n"
        header += "Connection: close\r\n"
        if let corsOrigin {
            header += "Access-Control-Allow-Origin: \(corsOrigin)\r\n"
            header += "Vary: Origin\r\n"
        }
        header += "\r\n"

        guard writeAll(fd: fd, data: Data(header.utf8)) else { return }

        var remaining = totalSize
        while remaining > 0 {
            let toRead = Int(min(Int64(262_144), remaining))
            guard let chunk = try? handle.read(upToCount: toRead), !chunk.isEmpty else { break }
            if !writeAll(fd: fd, data: chunk) { break }
            remaining -= Int64(chunk.count)
        }
    }

    private static func encodeBrowserJPEG(cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        var written = 0
        let total = data.count
        while written < total {
            let n = data.withUnsafeBytes { rawBuf -> Int in
                guard let base = rawBuf.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: written), total - written, 0)
            }
            if n <= 0 {
                if errno == EINTR { continue }
                return false
            }
            written += n
        }
        return true
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count && !aBytes.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }
}
