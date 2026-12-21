import Foundation
import SlimVidCore

struct DownloadedImage: Sendable {
    let fileURL: URL
    let fileName: String
    let fileSizeBytes: Int64
}

enum ImageDownloader {
    private static let maxBytes: Int64 = 150 * 1024 * 1024

    static func download(
        urlString: String,
        referer: String?,
        fallbackTitle: String?,
        destinationDirectory: URL
    ) async throws -> DownloadedImage {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw NSError(
                domain: "SlimVidImageDownload",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Поддерживаются только ссылки http:// и https://"]
            )
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 35)
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("image/avif,image/webp,image/apng,image/png,image/jpeg,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let referer, WebDownloader.isHTTPURL(referer) {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "SlimVidImageDownload",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Сервер вернул код \(http.statusCode) при загрузке картинки."]
            )
        }

        guard !data.isEmpty else {
            throw NSError(
                domain: "SlimVidImageDownload",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Скачанный файл изображения пуст."]
            )
        }
        guard Int64(data.count) <= maxBytes else {
            throw NSError(
                domain: "SlimVidImageDownload",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "Картинка слишком большая (> 150 МБ)."]
            )
        }

        let contentType = (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Type")?
            .lowercased() ?? ""

        if contentType.contains("text/html") || looksLikeHTML(data) {
            throw NSError(
                domain: "SlimVidImageDownload",
                code: 415,
                userInfo: [NSLocalizedDescriptionKey: "По ссылке отдаётся веб-страница, а не картинка (сайт требует авторизацию или блокирует прямую загрузку)."]
            )
        }

        let ext = detectExtension(data: data, contentType: contentType, url: url)
        let stem = deriveStem(url: url, fallbackTitle: fallbackTitle)
        let fileName = "\(stem).\(ext)"

        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let fileURL = destinationDirectory.appendingPathComponent(fileName, isDirectory: false)
        try data.write(to: fileURL, options: .atomic)

        return DownloadedImage(
            fileURL: fileURL,
            fileName: fileName,
            fileSizeBytes: Int64(data.count)
        )
    }

    private static func looksLikeHTML(_ data: Data) -> Bool {
        let head = String(data: data.prefix(256), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return head.hasPrefix("<!doctype html") || head.hasPrefix("<html") || head.hasPrefix("<head")
    }

    private static func detectExtension(data: Data, contentType: String, url: URL) -> String {
        let bytes = Array(data.prefix(16))
        if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return "png"
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if brand.hasPrefix("avi") { return "avif" }
            if brand.hasPrefix("hei") || brand.hasPrefix("mif") { return "heic" }
        }
        if bytes.count >= 2, bytes[0] == 0x42, bytes[1] == 0x4D {
            return "bmp"
        }
        if bytes.count >= 4,
           ((bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)) {
            return "tiff"
        }

        if contentType.contains("image/png") { return "png" }
        if contentType.contains("image/jpeg") || contentType.contains("image/jpg") { return "jpg" }
        if contentType.contains("image/webp") { return "webp" }
        if contentType.contains("image/avif") { return "avif" }
        if contentType.contains("image/heic") || contentType.contains("image/heif") { return "heic" }

        let urlExt = url.pathExtension.lowercased()
        if SupportedImageFormats.isSupportedExtension(urlExt) {
            return urlExt == "jpeg" ? "jpg" : urlExt
        }
        return "png"
    }

    private static func deriveStem(url: URL, fallbackTitle: String?) -> String {
        let lastComp = url.deletingPathExtension().lastPathComponent
        let cleanLast = WebDownloader.sanitizeTitle(lastComp)
        if !cleanLast.isEmpty && cleanLast != "video" && cleanLast != "image" && cleanLast.count >= 2 {
            return String(cleanLast.prefix(80))
        }
        let titleClean = WebDownloader.sanitizeTitle(fallbackTitle)
        if !titleClean.isEmpty && titleClean != "video" {
            return String(titleClean.prefix(80))
        }
        return "image_\(Int(Date().timeIntervalSince1970))"
    }
}
