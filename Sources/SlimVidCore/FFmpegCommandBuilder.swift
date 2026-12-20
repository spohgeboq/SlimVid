import Foundation

public enum FFmpegCommandBuilder {
    /// Builds a shell-free argument array for `Process` targeting `ffmpeg`.
    public static func buildArguments(
        inputURL: URL,
        outputURL: URL,
        metadata: VideoMetadata,
        preset: CompressionPreset
    ) -> [String] {
        let inputPath = inputURL.path(percentEncoded: false)
        let outputPath = outputURL.path(percentEncoded: false)

        var args: [String] = [
            "-hide_banner",
            "-nostdin",
            "-y",
            "-v", "error",
            "-stats_period", "0.25",
            "-progress", "pipe:1",
            "-i", inputPath
        ]

        // Audio-only extraction modes (MP3 / M4A)
        if preset == .audioMP3 {
            args += [
                "-vn",
                "-map", "0:a:0",
                "-c:a", "libmp3lame",
                "-b:a", "192k",
                "-ar", "44100",
                "-f", "mp3",
                outputPath
            ]
            return args
        }

        if preset == .audioM4A {
            args += [
                "-vn",
                "-map", "0:a:0",
                "-c:a", "aac",
                "-b:a", "192k",
                "-movflags", "+faststart",
                "-f", "ipod",
                outputPath
            ]
            return args
        }

        args += ["-map", "0:v:\(metadata.videoStreamOrdinal)"]

        // Video filter: guarantee even dimensions for yuv420p, and downscale cleanly for webLightweight.
        if let vf = buildVideoFilter(metadata: metadata, preset: preset) {
            args += ["-vf", vf]
        }

        // Video encoder & pixel format.
        args += [
            "-c:v", "libx264",
            "-preset", "medium",
            "-crf", "\(preset.crf)",
            "-pix_fmt", "yuv420p"
        ]

        // Frame rate handling: passthrough for native modes, capped max FPS (<= 30) for Web/Telegram.
        // Note: FFmpeg forbids combining `-fpsmax` with `-fps_mode vfr`; `-fpsmax` alone keeps lower FPS intact while capping higher FPS.
        if let maxFPS = preset.maxFrameRate {
            args += ["-fpsmax", "\(maxFPS)"]
        } else {
            args += ["-fps_mode", "passthrough"]
        }

        // Color tagging: preserve HDR metadata if present; standardize SDR to bt709/tv for QuickTime & browsers.
        if metadata.color.isHDR {
            if let range = metadata.color.colorRange {
                args += ["-color_range", range]
            }
            if let space = metadata.color.colorSpace {
                args += ["-colorspace", space]
            }
            if let primaries = metadata.color.colorPrimaries {
                args += ["-color_primaries", primaries]
            }
            if let trc = metadata.color.colorTransfer {
                args += ["-color_trc", trc]
            }
        } else {
            args += [
                "-color_range", "tv",
                "-colorspace", "bt709",
                "-color_primaries", "bt709",
                "-color_trc", "bt709"
            ]
        }

        // Audio handling: encode to AAC 192k when audio exists, explicitly drop audio otherwise.
        if metadata.hasAudio {
            args += [
                "-map", "0:a?",
                "-c:a", "aac",
                "-b:a", "192k"
            ]
        } else {
            args += ["-an"]
        }

        // Fast-start MP4 container.
        args += [
            "-movflags", "+faststart",
            "-f", "mp4",
            outputPath
        ]

        return args
    }

    internal static func buildVideoFilter(
        metadata: VideoMetadata,
        preset: CompressionPreset
    ) -> String? {
        var filters: [String] = []
        let isFullRangeSDR = !metadata.color.isHDR && metadata.color.colorRange?.lowercased() == "pc"

        if let maxWidth = preset.maxWidth {
            let needsDownscale = metadata.displayWidth <= 0 || metadata.displayWidth > maxWidth
            if needsDownscale {
                if isFullRangeSDR {
                    filters.append("scale=w='trunc(min(\(maxWidth),iw)/2)*2':h=-2:flags=lanczos:in_range=pc:out_range=tv")
                } else {
                    filters.append("scale=w='trunc(min(\(maxWidth),iw)/2)*2':h=-2:flags=lanczos")
                }
            } else if metadata.hasOddDimensions {
                if isFullRangeSDR {
                    filters.append("scale=trunc(iw/2)*2:trunc(ih/2)*2:in_range=pc:out_range=tv")
                } else {
                    filters.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
                }
            } else if isFullRangeSDR {
                filters.append("scale=in_range=pc:out_range=tv")
            }
        } else if metadata.hasOddDimensions {
            if isFullRangeSDR {
                filters.append("scale=trunc(iw/2)*2:trunc(ih/2)*2:in_range=pc:out_range=tv")
            } else {
                filters.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
            }
        } else if isFullRangeSDR {
            filters.append("scale=in_range=pc:out_range=tv")
        }

        // FFmpeg 8+/9+ frame properties take precedence over codec color options during filtergraph output.
        // Adding zero-copy `setparams` ensures both H.264 VUI and MP4 `colr` (nclc 1-1-1) tags are preserved for QuickTime/browsers.
        if !metadata.color.isHDR {
            filters.append("setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=bt709")
        }

        return filters.isEmpty ? nil : filters.joined(separator: ",")
    }
}
