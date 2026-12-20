import Foundation

public enum CompressionPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    case balanced
    case maxQuality
    case webLightweight
    case audioMP3
    case audioM4A

    public var id: String { rawValue }

    public var isAudioOnly: Bool {
        self == .audioMP3 || self == .audioM4A
    }

    public var outputExtension: String {
        switch self {
        case .balanced, .maxQuality, .webLightweight: return "mp4"
        case .audioMP3: return "mp3"
        case .audioM4A: return "m4a"
        }
    }

    public var outputSuffix: String {
        switch self {
        case .balanced, .maxQuality, .webLightweight: return "_compressed"
        case .audioMP3, .audioM4A: return "_audio"
        }
    }

    public var title: String {
        switch self {
        case .balanced:
            return "Баланс"
        case .maxQuality:
            return "Макс. качество"
        case .webLightweight:
            return "Суперлёгкое"
        case .audioMP3:
            return "Звук MP3"
        case .audioM4A:
            return "Звук M4A"
        }
    }

    public var subtitle: String {
        switch self {
        case .balanced:
            return "Родное разрешение и FPS · CRF 24 · как оригинал"
        case .maxQuality:
            return "Родное разрешение и FPS · CRF 20 · максимум деталей"
        case .webLightweight:
            return "До 1920px · макс. 30 fps · CRF 25 · Web / Telegram"
        case .audioMP3:
            return "Только звук · MP3 192 kbps · универсальный формат"
        case .audioM4A:
            return "Только звук · M4A (AAC 192k) · нативный формат Apple"
        }
    }

    public var shortBadge: String {
        switch self {
        case .balanced:
            return "Баланс"
        case .maxQuality:
            return "Макс. качество"
        case .webLightweight:
            return "Web / TG"
        case .audioMP3:
            return "MP3"
        case .audioM4A:
            return "M4A"
        }
    }

    public var crf: Int {
        switch self {
        case .balanced: return 24
        case .maxQuality: return 20
        case .webLightweight: return 25
        case .audioMP3, .audioM4A: return 0
        }
    }

    public var maxWidth: Int? {
        switch self {
        case .balanced, .maxQuality, .audioMP3, .audioM4A: return nil
        case .webLightweight: return 1920
        }
    }

    public var maxFrameRate: Int? {
        switch self {
        case .balanced, .maxQuality, .audioMP3, .audioM4A: return nil
        case .webLightweight: return 30
        }
    }
}

public enum SupportedVideoFormats {
    public static let extensions: Set<String> = ["mov", "mp4", "m4v", "mkv", "webm"]

    public static func isSupported(url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }
}

public struct FFmpegBinaries: Sendable, Equatable {
    public let ffmpegURL: URL
    public let ffprobeURL: URL
    public let versionLine: String?

    public init(ffmpegURL: URL, ffprobeURL: URL, versionLine: String? = nil) {
        self.ffmpegURL = ffmpegURL
        self.ffprobeURL = ffprobeURL
        self.versionLine = versionLine
    }
}

public struct ColorMetadata: Sendable, Equatable {
    public let colorRange: String?
    public let colorSpace: String?
    public let colorPrimaries: String?
    public let colorTransfer: String?
    public let pixelFormat: String?

    public init(
        colorRange: String? = nil,
        colorSpace: String? = nil,
        colorPrimaries: String? = nil,
        colorTransfer: String? = nil,
        pixelFormat: String? = nil
    ) {
        self.colorRange = colorRange
        self.colorSpace = colorSpace
        self.colorPrimaries = colorPrimaries
        self.colorTransfer = colorTransfer
        self.pixelFormat = pixelFormat
    }

    public var isHDR: Bool {
        let trc = colorTransfer?.lowercased() ?? ""
        let primaries = colorPrimaries?.lowercased() ?? ""
        let space = colorSpace?.lowercased() ?? ""
        if trc == "smpte2084" || trc == "arib-std-b67" {
            return true
        }
        if primaries == "bt2020" || space.hasPrefix("bt2020") {
            return true
        }
        return false
    }
}

public struct VideoMetadata: Sendable, Equatable {
    public let durationSeconds: Double?
    public let width: Int
    public let height: Int
    public let displayWidth: Int
    public let displayHeight: Int
    public let frameRate: Double?
    public let hasAudio: Bool
    public let videoStreamOrdinal: Int
    public let videoCodec: String?
    public let audioCodec: String?
    public let color: ColorMetadata
    public let fileSizeBytes: Int64

    public init(
        durationSeconds: Double?,
        width: Int,
        height: Int,
        displayWidth: Int? = nil,
        displayHeight: Int? = nil,
        frameRate: Double?,
        hasAudio: Bool,
        videoStreamOrdinal: Int = 0,
        videoCodec: String? = nil,
        audioCodec: String? = nil,
        color: ColorMetadata = ColorMetadata(),
        fileSizeBytes: Int64 = 0
    ) {
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
        self.displayWidth = displayWidth ?? width
        self.displayHeight = displayHeight ?? height
        self.frameRate = frameRate
        self.hasAudio = hasAudio
        self.videoStreamOrdinal = videoStreamOrdinal
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.color = color
        self.fileSizeBytes = fileSizeBytes
    }

    public var hasOddDimensions: Bool {
        width <= 0 || height <= 0 || (width % 2 != 0) || (height % 2 != 0)
    }

    public var summaryLine: String {
        var parts: [String] = []
        if displayWidth == 0 && displayHeight == 0 && hasAudio {
            parts.append(audioCodec?.uppercased() ?? "Аудио")
            if let duration = durationSeconds, duration > 0 {
                parts.append(SlimVidFormatters.duration(duration))
            }
            return parts.joined(separator: " · ")
        }
        if displayWidth > 0 && displayHeight > 0 {
            parts.append("\(displayWidth)×\(displayHeight)")
        }
        if let fps = frameRate, fps > 0 {
            let rounded = (fps * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.05 {
                parts.append("\(Int(rounded.rounded())) fps")
            } else {
                parts.append(String(format: "%.1f fps", rounded))
            }
        }
        if let duration = durationSeconds, duration > 0 {
            parts.append(SlimVidFormatters.duration(duration))
        }
        parts.append(hasAudio ? "со звуком" : "без звука")
        return parts.joined(separator: " · ")
    }
}

public struct ProgressUpdate: Sendable, Equatable {
    public let fraction: Double
    public let outTimeSeconds: Double
    public let speed: Double?
    public let etaSeconds: Double?
    public let isFinalizing: Bool

    public init(
        fraction: Double,
        outTimeSeconds: Double,
        speed: Double?,
        etaSeconds: Double?,
        isFinalizing: Bool = false
    ) {
        self.fraction = fraction
        self.outTimeSeconds = outTimeSeconds
        self.speed = speed
        self.etaSeconds = etaSeconds
        self.isFinalizing = isFinalizing
    }
}

public struct CompressionResult: Sendable, Equatable {
    public let outputURL: URL
    public let originalSizeBytes: Int64
    public let compressedSizeBytes: Int64
    public let elapsedSeconds: Double
    public let originalTrashed: Bool
    public let trashWarning: String?

    public init(
        outputURL: URL,
        originalSizeBytes: Int64,
        compressedSizeBytes: Int64,
        elapsedSeconds: Double,
        originalTrashed: Bool = false,
        trashWarning: String? = nil
    ) {
        self.outputURL = outputURL
        self.originalSizeBytes = originalSizeBytes
        self.compressedSizeBytes = compressedSizeBytes
        self.elapsedSeconds = elapsedSeconds
        self.originalTrashed = originalTrashed
        self.trashWarning = trashWarning
    }

    public var savedBytes: Int64 {
        originalSizeBytes - compressedSizeBytes
    }

    /// Positive number means size decreased (e.g. 94 for -94%); negative means increased.
    public var reductionPercentage: Int {
        guard originalSizeBytes > 0 else { return 0 }
        let ratio = Double(originalSizeBytes - compressedSizeBytes) / Double(originalSizeBytes)
        return Int((ratio * 100.0).rounded())
    }

    public var formattedChangeBadge: String {
        let pct = reductionPercentage
        if pct > 0 {
            return "−\(pct)%"
        } else if pct < 0 {
            return "+\(abs(pct))%"
        } else {
            return "0%"
        }
    }

    public var formattedSummary: String {
        let from = SlimVidFormatters.fileSize(originalSizeBytes)
        let to = SlimVidFormatters.fileSize(compressedSizeBytes)
        return "\(from) → \(to) (\(formattedChangeBadge))"
    }
}

public enum SlimVidError: Error, LocalizedError, Sendable {
    case binariesNotFound(searchedPaths: [String])
    case invalidInputFile(String)
    case noVideoStream(String)
    case noAudioStream(String)
    case ffprobeFailed(code: Int32, stderr: String)
    case ffmpegFailed(code: Int32, stderr: String)
    case outputFileMissing
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .binariesNotFound(let paths):
            return "Не найден FFmpeg. Проверены пути: \(paths.joined(separator: ", ")). Установите через Homebrew: brew install ffmpeg-full"
        case .invalidInputFile(let name):
            return "Файл «\(name)» недоступен или не является поддерживаемым видео."
        case .noVideoStream(let name):
            return "В файле «\(name)» не найдена видеодорожка."
        case .noAudioStream(let name):
            return "В файле «\(name)» нет аудиодорожки — невозможно извлечь звук."
        case .ffprobeFailed(let code, let stderr):
            let tail = Self.cleanTail(stderr)
            return tail.isEmpty ? "Ошибка анализа видео (ffprobe код \(code))." : "Ошибка анализа видео: \(tail)"
        case .ffmpegFailed(let code, let stderr):
            let tail = Self.cleanTail(stderr)
            return tail.isEmpty ? "Ошибка сжатия (ffmpeg код \(code))." : "Ошибка сжатия: \(tail)"
        case .outputFileMissing:
            return "FFmpeg завершился, но итоговый файл не был создан или оказался пустым."
        case .cancelled:
            return "Сжатие отменено."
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

public enum SlimVidFormatters {
    public static func fileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        let raw = formatter.string(fromByteCount: max(0, bytes))
        return localizeUnitsToRussian(raw)
    }

    private static func localizeUnitsToRussian(_ value: String) -> String {
        value
            .replacingOccurrences(of: " bytes", with: " Б")
            .replacingOccurrences(of: " byte", with: " Б")
            .replacingOccurrences(of: " KB", with: " КБ")
            .replacingOccurrences(of: " MB", with: " МБ")
            .replacingOccurrences(of: " GB", with: " ГБ")
            .replacingOccurrences(of: " TB", with: " ТБ")
    }

    public static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%02d:%02d", minutes, secs)
        }
    }

    public static func eta(_ seconds: Double) -> String {
        if !seconds.isFinite || seconds < 0 {
            return "расчёт…"
        }
        let rounded = Int(seconds.rounded())
        if rounded < 1 {
            return "< 1 сек"
        }
        if rounded < 60 {
            return "~\(rounded) сек"
        }
        let minutes = rounded / 60
        let secs = rounded % 60
        if minutes < 60 {
            return secs == 0 ? "~\(minutes) мин" : "~\(minutes) мин \(secs) сек"
        }
        let hours = minutes / 60
        let remMin = minutes % 60
        return remMin == 0 ? "~\(hours) ч" : "~\(hours) ч \(remMin) мин"
    }
}
