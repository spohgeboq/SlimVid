import AppKit
import AVFoundation
import Foundation
import ImageIO
import QuickLookThumbnailing
import SlimVidCore

enum ThumbnailService {
    static func generateThumbnail(for url: URL, size: CGSize = CGSize(width: 128, height: 88)) async -> NSImage? {
        if SupportedImageFormats.isSupported(url: url),
           let imgThumb = imageIOThumbnail(for: url, maxPixelSize: Int(max(size.width, size.height) * 2)) {
            return imgThumb
        }
        if let qlImage = await quickLookThumbnail(for: url, size: size) {
            return qlImage
        }
        return await avAssetThumbnail(for: url, size: size)
    }

    private static func imageIOThumbnail(for url: URL, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
    }

    private static func quickLookThumbnail(for url: URL, size: CGSize) async -> NSImage? {
        await withCheckedContinuation { continuation in
            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: size,
                scale: 2.0,
                representationTypes: .thumbnail
            )
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
    }

    private static func avAssetThumbnail(for url: URL, size: CGSize) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: size.width * 2, height: size.height * 2)

        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { cgImage, _, _ in
                if let cgImage {
                    let image = NSImage(cgImage: cgImage, size: size)
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
