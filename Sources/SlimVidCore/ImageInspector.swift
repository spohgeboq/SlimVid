import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageInspector {
    /// Inspects an image on disk using native macOS ImageIO without decoding full pixel buffers.
    public static func inspect(url: URL) throws -> ImageMetadata {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw SlimVidImageError.invalidImage(url.lastPathComponent)
        }

        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        var width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        var height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1

        // EXIF orientations 5..8 rotate the image 90°/270°, swapping visual width and height.
        if (5...8).contains(orientation) {
            swap(&width, &height)
        }

        guard width > 0 && height > 0 else {
            throw SlimVidImageError.invalidImage(url.lastPathComponent)
        }

        let hasAlpha = (props[kCGImagePropertyHasAlpha] as? Bool) ?? false
        let format: String = {
            if let utiStr = CGImageSourceGetType(source) as String?,
               let uti = UTType(utiStr),
               let ext = uti.preferredFilenameExtension {
                return ext.lowercased() == "jpeg" ? "jpg" : ext.lowercased()
            }
            let ext = url.pathExtension.lowercased()
            return ext == "jpeg" ? "jpg" : (ext.isEmpty ? "img" : ext)
        }()

        let fileSize = fileSizeBytes(at: url)
        return ImageMetadata(
            width: width,
            height: height,
            fileSizeBytes: fileSize,
            format: format,
            hasAlpha: hasAlpha,
            orientation: orientation
        )
    }

    /// Loads an image into a CGImage with EXIF orientation normalized upright.
    public static func loadOrientedCGImage(from url: URL) throws -> CGImage {
        let ciOptions: [CIImageOption: Any] = [.applyOrientationProperty: true]
        guard let ciImage = CIImage(contentsOf: url, options: ciOptions) else {
            // Fallback to CGImageSource
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw SlimVidImageError.invalidImage(url.lastPathComponent)
            }
            return cgImage
        }

        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else {
            throw SlimVidImageError.invalidImage(url.lastPathComponent)
        }

        let colorSpace = ciImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CIContext(options: [.workingColorSpace: colorSpace, .useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(ciImage, from: extent) else {
            throw SlimVidImageError.invalidImage(url.lastPathComponent)
        }
        return cgImage
    }

    /// Checks whether an image actually contains any non-opaque pixel (alpha < 252).
    /// macOS screenshots are saved as RGBA PNG even when completely opaque!
    public static func hasRealTransparency(cgImage: CGImage) -> Bool {
        let alphaInfo = cgImage.alphaInfo
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }

        // Downsample to max 256x256 RGBA8 for an instant (<2ms) pixel alpha scan.
        // Buffer MUST start zeroed + blendMode .copy so transparent pixels are never composited over opaque white!
        let maxSide = 256
        let w = min(maxSide, max(1, cgImage.width))
        let h = min(maxSide, max(1, cgImage.height))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)

        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return true
        }
        ctx.interpolationQuality = .low
        ctx.setBlendMode(.copy)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var idx = 3
        let count = pixels.count
        while idx < count {
            if pixels[idx] < 250 {
                return true
            }
            idx += 4
        }
        return false
    }

    /// Writes a CGImage to PNG or JPEG using native macOS ImageIO.
    public static func write(
        cgImage: CGImage,
        to url: URL,
        type: UTType,
        quality: Double? = nil
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw SlimVidImageError.compressionFailed("Не удалось создать файл \(url.lastPathComponent)")
        }

        var options: [CFString: Any] = [:]
        if let quality {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        if type == .jpeg {
            options[kCGImageDestinationOptimizeColorForSharing] = true
        }

        CGImageDestinationAddImage(dest, cgImage, options.isEmpty ? nil : options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw SlimVidImageError.compressionFailed("Ошибка записи файла \(url.lastPathComponent)")
        }
    }

    public static func fileSizeBytes(at url: URL) -> Int64 {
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
}
