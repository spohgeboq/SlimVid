import Foundation

public enum SupportedImageFormats {
    public static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "bmp", "tiff", "tif", "avif"
    ]

    public static func isSupported(url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    public static func isSupportedExtension(_ ext: String) -> Bool {
        extensions.contains(ext.lowercased())
    }
}

public enum SupportedMediaFormats {
    public static func isVideo(url: URL) -> Bool {
        SupportedVideoFormats.isSupported(url: url)
    }

    public static func isImage(url: URL) -> Bool {
        SupportedImageFormats.isSupported(url: url)
    }

    public static func isSupported(url: URL) -> Bool {
        isVideo(url: url) || isImage(url: url)
    }
}

public enum ImageActionPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case upscale2x
    case upscale4x
    case removeBackground
    case compressImage

    public var id: String { rawValue }

    public var isUpscale: Bool {
        self == .upscale2x || self == .upscale4x
    }

    public var upscaleFactor: Int? {
        switch self {
        case .upscale2x: return 2
        case .upscale4x: return 4
        case .removeBackground, .compressImage: return nil
        }
    }

    public var title: String {
        switch self {
        case .upscale2x: return "Апскейл 2×"
        case .upscale4x: return "Апскейл 4×"
        case .removeBackground: return "Без фона"
        case .compressImage: return "Сжать"
        }
    }

    public var subtitle: String {
        switch self {
        case .upscale2x:
            return "AI-увеличение 2× · чёткие детали без мыла"
        case .upscale4x:
            return "AI-увеличение 4× · максимум резкости и текстур"
        case .removeBackground:
            return "Apple Vision · прозрачный PNG за секунду"
        case .compressImage:
            return "Лёгкий вес · чёткий текст и цвета без потерь на глаз"
        }
    }

    public var shortBadge: String {
        switch self {
        case .upscale2x: return "AI 2×"
        case .upscale4x: return "AI 4×"
        case .removeBackground: return "Без фона"
        case .compressImage: return "Сжатие"
        }
    }

    public var outputSuffix: String {
        switch self {
        case .upscale2x: return "_upscaled_2x"
        case .upscale4x: return "_upscaled_4x"
        case .removeBackground: return "_nobg"
        case .compressImage: return "_compressed"
        }
    }
}

public enum UpscaleModel: String, CaseIterable, Identifiable, Sendable, Codable {
    case photo
    case artUI

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .photo: return "Фото"
        case .artUI: return "Арт / UI"
        }
    }

    public var subtitle: String {
        switch self {
        case .photo: return "UltraSharp 4× · фото, портреты, товары"
        case .artUI: return "Digital Art 4× · скриншоты, иллюстрации, текст"
        }
    }

    public var modelName: String {
        switch self {
        case .photo: return "ultrasharp-4x"
        case .artUI: return "digital-art-4x"
        }
    }

    public var nativeScale: Int { 4 }
}

public struct UpscalerInstallation: Sendable, Equatable {
    public let binaryURL: URL
    public let modelsDirectoryURL: URL
    public let availableModels: [UpscaleModel]

    public init(binaryURL: URL, modelsDirectoryURL: URL, availableModels: [UpscaleModel]) {
        self.binaryURL = binaryURL
        self.modelsDirectoryURL = modelsDirectoryURL
        self.availableModels = availableModels
    }

    public func resolvedModel(preferred: UpscaleModel) -> UpscaleModel? {
        if availableModels.contains(preferred) {
            return preferred
        }
        return availableModels.first
    }
}

public struct ImageMetadata: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let fileSizeBytes: Int64
    public let format: String
    public let hasAlpha: Bool
    public let orientation: Int

    public init(
        width: Int,
        height: Int,
        fileSizeBytes: Int64,
        format: String,
        hasAlpha: Bool = false,
        orientation: Int = 1
    ) {
        self.width = width
        self.height = height
        self.fileSizeBytes = fileSizeBytes
        self.format = format
        self.hasAlpha = hasAlpha
        self.orientation = orientation
    }

    public var summaryLine: String {
        var parts: [String] = []
        if width > 0 && height > 0 {
            parts.append("\(width)×\(height)")
        }
        if !format.isEmpty {
            parts.append(format.uppercased())
        }
        if fileSizeBytes > 0 {
            parts.append(SlimVidFormatters.fileSize(fileSizeBytes))
        }
        return parts.joined(separator: " · ")
    }
}

public struct ImageProgressUpdate: Sendable, Equatable {
    public let fraction: Double
    public let statusText: String

    public init(fraction: Double, statusText: String) {
        self.fraction = max(0.0, min(1.0, fraction))
        self.statusText = statusText
    }
}

public struct ImageProcessResult: Sendable, Equatable {
    public let outputURL: URL
    public let preset: ImageActionPreset
    public let model: UpscaleModel?
    public let originalWidth: Int
    public let originalHeight: Int
    public let outputWidth: Int
    public let outputHeight: Int
    public let originalSizeBytes: Int64
    public let outputSizeBytes: Int64
    public let elapsedSeconds: Double
    public let wasCapped: Bool
    public let originalTrashed: Bool
    public let trashWarning: String?

    public init(
        outputURL: URL,
        preset: ImageActionPreset,
        model: UpscaleModel?,
        originalWidth: Int,
        originalHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        originalSizeBytes: Int64,
        outputSizeBytes: Int64,
        elapsedSeconds: Double,
        wasCapped: Bool = false,
        originalTrashed: Bool = false,
        trashWarning: String? = nil
    ) {
        self.outputURL = outputURL
        self.preset = preset
        self.model = model
        self.originalWidth = originalWidth
        self.originalHeight = originalHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.originalSizeBytes = originalSizeBytes
        self.outputSizeBytes = outputSizeBytes
        self.elapsedSeconds = elapsedSeconds
        self.wasCapped = wasCapped
        self.originalTrashed = originalTrashed
        self.trashWarning = trashWarning
    }

    public var savedBytes: Int64 {
        originalSizeBytes - outputSizeBytes
    }

    public var reductionPercentage: Int {
        guard originalSizeBytes > 0 else { return 0 }
        let ratio = Double(originalSizeBytes - outputSizeBytes) / Double(originalSizeBytes)
        return Int((ratio * 100.0).rounded())
    }

    public var originalDimensionsText: String {
        "\(originalWidth)×\(originalHeight)"
    }

    public var outputDimensionsText: String {
        "\(outputWidth)×\(outputHeight)"
    }

    public var dimensionsTransitionText: String {
        "\(originalWidth)×\(originalHeight) → \(outputWidth)×\(outputHeight)"
    }

    public var formattedChangeBadge: String {
        switch preset {
        case .upscale2x:
            return wasCapped ? "2× (макс)" : "2×"
        case .upscale4x:
            return wasCapped ? "4× (макс)" : "4×"
        case .removeBackground:
            return "PNG"
        case .compressImage:
            let pct = reductionPercentage
            if pct > 0 { return "−\(pct)%" }
            if pct < 0 { return "+\(abs(pct))%" }
            return "0%"
        }
    }

    public var badgeIsPositive: Bool {
        switch preset {
        case .upscale2x, .upscale4x, .removeBackground:
            return true
        case .compressImage:
            return reductionPercentage > 0
        }
    }

    public var formattedHeadline: String {
        switch preset {
        case .upscale2x, .upscale4x:
            return dimensionsTransitionText
        case .removeBackground:
            return "Фон удалён · \(outputDimensionsText)"
        case .compressImage:
            let from = SlimVidFormatters.fileSize(originalSizeBytes)
            let to = SlimVidFormatters.fileSize(outputSizeBytes)
            return "\(from) → \(to)"
        }
    }
}

public enum SlimVidImageError: Error, LocalizedError, Sendable {
    case upscalerNotInstalled(searchedPaths: [String])
    case modelMissing(String)
    case invalidImage(String)
    case upscalerFailed(code: Int32, stderr: String)
    case backgroundRemovalFailed(String)
    case compressionFailed(String)
    case outputMissing
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .upscalerNotInstalled:
            return "AI-апскейлер не установлен. Запустите ./scripts/build_app.sh для автоматической установки движка и моделей."
        case .modelMissing(let name):
            return "Не найдена AI-модель «\(name)». Запустите ./scripts/build_app.sh."
        case .invalidImage(let name):
            return "Не удалось прочитать изображение «\(name)». Поддерживаются PNG, JPG, WEBP, HEIC, TIFF и BMP."
        case .upscalerFailed(let code, let stderr):
            let tail = Self.cleanTail(stderr)
            return tail.isEmpty ? "Ошибка AI-апскейла (код \(code))." : "Ошибка AI-апскейла: \(tail)"
        case .backgroundRemovalFailed(let reason):
            return "Не удалось удалить фон: \(reason)"
        case .compressionFailed(let reason):
            return "Не удалось сжать изображение: \(reason)"
        case .outputMissing:
            return "Обработка завершилась, но итоговый файл изображения не был создан."
        case .cancelled:
            return "Обработка изображения отменена."
        }
    }

    private static func cleanTail(_ text: String) -> String {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.suffix(2).joined(separator: " ")
    }
}
