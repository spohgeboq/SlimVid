import CoreGraphics
import Foundation
import ImageIO
import SlimVidCore
import UniformTypeIdentifiers

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: Bool, _ message: String, file: String = #fileID, line: Int = #line) throws {
    if !condition {
        throw TestFailure(description: "Assertion failed at \(file):\(line): \(message)")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "", file: String = #fileID, line: Int = #line) throws {
    if actual != expected {
        let extra = message.isEmpty ? "" : " (\(message))"
        throw TestFailure(description: "Assertion failed at \(file):\(line): expected \(expected), got \(actual)\(extra)")
    }
}

func valueAfter(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

func generateTestVideo(
    ffmpegURL: URL,
    outputURL: URL,
    width: Int,
    height: Int,
    fps: Int,
    durationSeconds: Int,
    withAudio: Bool,
    highBitrateSource: Bool
) throws {
    var args: [String] = [
        "-hide_banner", "-nostdin", "-y", "-v", "error",
        "-f", "lavfi",
        "-i", "testsrc2=size=\(width)x\(height):rate=\(fps):duration=\(durationSeconds)"
    ]
    if withAudio {
        args += [
            "-f", "lavfi",
            "-i", "sine=frequency=440:duration=\(durationSeconds)"
        ]
    }
    if highBitrateSource {
        // Use rgb24 -> yuv444p so odd dimensions like 2561x1441 are genuinely preserved in the test .mov.
        args += ["-vf", "format=yuv444p,scale=\(width):\(height)", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "6", "-pix_fmt", "yuv444p"]
    } else {
        args += ["-c:v", "libx264", "-preset", "ultrafast", "-crf", "18", "-pix_fmt", "yuv420p"]
    }
    if withAudio {
        args += ["-c:a", "aac", "-b:a", "128k"]
    }
    args.append(outputURL.path(percentEncoded: false))

    let process = Process()
    process.executableURL = ffmpegURL
    process.arguments = args
    let errPipe = Pipe()
    process.standardError = errPipe
    try process.run()
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        let errStr = String(data: errData, encoding: .utf8) ?? ""
        throw TestFailure(description: "Failed generating test video (\(process.terminationStatus)): \(errStr)")
    }
}

/// Verifies MP4 has `moov` atom before `mdat` atom (`-movflags +faststart`).
func hasFastStartAtomOrder(at url: URL) throws -> Bool {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }

    var offset: UInt64 = 0
    var moovOffset: UInt64?
    var mdatOffset: UInt64?

    let fileSize = (try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? NSNumber)?.uint64Value ?? 0

    while offset + 8 <= fileSize {
        try handle.seek(toOffset: offset)
        guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
        let size32 = header.withUnsafeBytes { ptr in
            UInt32(bigEndian: ptr.load(fromByteOffset: 0, as: UInt32.self))
        }
        let atomType = String(bytes: header[4..<8], encoding: .ascii) ?? ""

        if atomType == "moov" && moovOffset == nil { moovOffset = offset }
        if atomType == "mdat" && mdatOffset == nil { mdatOffset = offset }
        if moovOffset != nil && mdatOffset != nil { break }

        var boxSize = UInt64(size32)
        if boxSize == 1 {
            guard let ext = try handle.read(upToCount: 8), ext.count == 8 else { break }
            boxSize = ext.withUnsafeBytes { ptr in
                UInt64(bigEndian: ptr.load(fromByteOffset: 0, as: UInt64.self))
            }
        } else if boxSize == 0 {
            break
        }
        if boxSize < 8 { break }
        offset += boxSize
    }

    if let moov = moovOffset, let mdat = mdatOffset {
        return moov < mdat
    }
    return false
}

final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _updates: [ProgressUpdate] = []
    func record(_ update: ProgressUpdate) { lock.withLock { _updates.append(update) } }
    var updates: [ProgressUpdate] { lock.withLock { _updates } }
}

final class ImageProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _updates: [ImageProgressUpdate] = []
    func record(_ update: ImageProgressUpdate) { lock.withLock { _updates.append(update) } }
    var updates: [ImageProgressUpdate] { lock.withLock { _updates } }
}

func generateTestPNG(at url: URL, width: Int, height: Int, transparentBorder: Bool = false) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw TestFailure(description: "Failed to allocate CGContext")
    }

    if transparentBorder {
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
    } else {
        ctx.setFillColor(red: 0.94, green: 0.96, blue: 0.99, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }

    // Draw rich textured foreground object in center so both AI upscaler and Vision foreground mask have clear subject.
    let cx = CGFloat(width) * 0.5
    let cy = CGFloat(height) * 0.5
    let r = min(CGFloat(width), CGFloat(height)) * 0.30
    ctx.setFillColor(red: 0.14, green: 0.38, blue: 0.85, alpha: 1.0)
    ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))

    ctx.setFillColor(red: 0.98, green: 0.62, blue: 0.18, alpha: 1.0)
    ctx.fill(CGRect(x: cx - r * 0.45, y: cy - r * 0.45, width: r * 0.9, height: r * 0.9))

    // Add fine stripes for detail & non-trivial PNG entropy
    ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.85)
    ctx.setLineWidth(2)
    for step in stride(from: -r * 0.4, through: r * 0.4, by: 8) {
        ctx.move(to: CGPoint(x: cx - r * 0.4, y: cy + step))
        ctx.addLine(to: CGPoint(x: cx + r * 0.4, y: cy + step))
    }
    ctx.strokePath()

    guard let cgImage = ctx.makeImage() else {
        throw TestFailure(description: "Failed to create CGImage")
    }
    try ImageInspector.write(cgImage: cgImage, to: url, type: .png)
}

@main
struct SlimVidVerify {
    static func main() async {
        let tests: [(String, () async throws -> Void)] = [
            ("1. FFmpegLocator resolves ffmpeg-full", testLocator),
            ("2. OutputPathResolver handles Cyrillic, spaces, NBSP, collisions", testOutputPathResolver),
            ("3. FFmpegCommandBuilder matches all 3 presets & SDR tags", testCommandBuilder),
            ("4. ProgressParser computes fraction & ETA cleanly", testProgressParser),
            ("5. E2E Balanced (CRF 24): odd 2561x1441 60fps silent .mov with Cyrillic + NBSP", testE2EBalancedSilentOddRetina),
            ("6. E2E Audio + Web/Telegram preset (downscale 2560->1920 @ <=30fps & no-upscale 720p@24fps)", testE2EAudioAndWebLightweight),
            ("7. E2E Cancellation cleans up temporary file", testE2ECancellationCleanup),
            ("8. E2E Audio-only extraction (MP3 / M4A) & silent-video guard", testE2EAudioOnlyExtraction),
            ("9. ImageUpscalerLocator finds upscayl-bin + UltraSharp & DigitalArt models", testImageUpscalerLocator),
            ("10. E2E AI Image Upscale 2x (Photo) & 4x (Art/UI) + Cyrillic + collision check", testE2EImageUpscale),
            ("11. E2E Apple Vision Background Removal produces transparent PNG", testE2EBackgroundRemoval),
            ("12. E2E Smart Image Compression (opaque JPG savings + transparent PNG preservation)", testE2EImageCompression)
        ]

        var passed = 0
        for (name, body) in tests {
            do {
                try await body()
                print("✅ PASS: \(name)")
                passed += 1
            } catch {
                print("❌ FAIL: \(name)\n   \(error)")
                exit(1)
            }
        }
        print("\n🎉 All \(passed)/\(tests.count) verification tests passed!")
    }

    static func testLocator() async throws {
        let binaries = try FFmpegLocator.locate()
        try expectEqual(binaries.ffmpegURL.path, "/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg")
        try expectEqual(binaries.ffprobeURL.path, "/opt/homebrew/opt/ffmpeg-full/bin/ffprobe")
        let version = await FFmpegLocator.readVersionSummary(for: binaries)
        try expect(version != nil && version!.contains("ffmpeg-full"), "Expected ffmpeg-full version summary, got \(String(describing: version))")
        print("   Detected: \(version ?? "unknown")")
    }

    static func testOutputPathResolver() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidPathTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let trickyName = "Запись\u{00A0}экрана — 2026-12-20 в\u{202F}19.20.00.mov"
        let inputURL = tempDir.appendingPathComponent(trickyName)
        FileManager.default.createFile(atPath: inputURL.path(percentEncoded: false), contents: Data([0x01]))

        let resolver = OutputPathResolver()
        let first = resolver.resolveUniqueOutputURL(for: inputURL, reserve: true)
        try expectEqual(first.lastPathComponent, "Запись\u{00A0}экрана — 2026-12-20 в\u{202F}19.20.00_compressed.mp4")

        let second = resolver.resolveUniqueOutputURL(for: inputURL, reserve: true)
        try expectEqual(second.lastPathComponent, "Запись\u{00A0}экрана — 2026-12-20 в\u{202F}19.20.00_compressed_2.mp4")

        resolver.releaseReservation(for: first)
        resolver.releaseReservation(for: second)
        FileManager.default.createFile(atPath: first.path(percentEncoded: false), contents: Data([0x02]))

        let afterDisk = resolver.resolveUniqueOutputURL(for: inputURL, reserve: false)
        try expectEqual(afterDisk.lastPathComponent, "Запись\u{00A0}экрана — 2026-12-20 в\u{202F}19.20.00_compressed_2.mp4")
    }

    static func testCommandBuilder() async throws {
        let oddSilent = VideoMetadata(durationSeconds: 10, width: 3421, height: 1815, frameRate: 60, hasAudio: false)
        let balanced = FFmpegCommandBuilder.buildArguments(
            inputURL: URL(fileURLWithPath: "/tmp/in.mov"),
            outputURL: URL(fileURLWithPath: "/tmp/out.mp4"),
            metadata: oddSilent,
            preset: .balanced
        )
        try expectEqual(valueAfter("-crf", in: balanced), "24")
        try expectEqual(valueAfter("-c:v", in: balanced), "libx264")
        try expectEqual(valueAfter("-preset", in: balanced), "medium")
        try expectEqual(valueAfter("-pix_fmt", in: balanced), "yuv420p")
        try expectEqual(valueAfter("-fps_mode", in: balanced), "passthrough")
        try expectEqual(
            valueAfter("-vf", in: balanced),
            "scale=trunc(iw/2)*2:trunc(ih/2)*2,setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=bt709"
        )
        try expectEqual(valueAfter("-color_range", in: balanced), "tv")
        try expectEqual(valueAfter("-colorspace", in: balanced), "bt709")
        try expectEqual(valueAfter("-color_primaries", in: balanced), "bt709")
        try expectEqual(valueAfter("-color_trc", in: balanced), "bt709")
        try expect(balanced.contains("-an"), "Expected -an for silent input")
        try expectEqual(valueAfter("-movflags", in: balanced), "+faststart")

        let evenAudio = VideoMetadata(durationSeconds: 10, width: 3420, height: 1814, frameRate: 60, hasAudio: true)
        let maxQ = FFmpegCommandBuilder.buildArguments(
            inputURL: URL(fileURLWithPath: "/tmp/in.mov"),
            outputURL: URL(fileURLWithPath: "/tmp/out.mp4"),
            metadata: evenAudio,
            preset: .maxQuality
        )
        try expectEqual(valueAfter("-crf", in: maxQ), "20")
        try expectEqual(
            valueAfter("-vf", in: maxQ),
            "setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=bt709"
        )
        try expectEqual(valueAfter("-c:a", in: maxQ), "aac")
        try expectEqual(valueAfter("-b:a", in: maxQ), "192k")

        let web = FFmpegCommandBuilder.buildArguments(
            inputURL: URL(fileURLWithPath: "/tmp/in.mov"),
            outputURL: URL(fileURLWithPath: "/tmp/out.mp4"),
            metadata: evenAudio,
            preset: .webLightweight
        )
        try expectEqual(valueAfter("-crf", in: web), "25")
        try expectEqual(valueAfter("-fps_mode", in: web), nil)
        try expectEqual(valueAfter("-fpsmax", in: web), "30")
        try expectEqual(
            valueAfter("-vf", in: web),
            "scale=w='trunc(min(1920,iw)/2)*2':h=-2:flags=lanczos,setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=bt709"
        )
    }

    static func testProgressParser() async throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let parser = ProgressParser(totalDurationSeconds: 20.0, startTime: start)
        let updates = parser.ingest(
            text: "out_time_us=5000000\nspeed=2.5x\nprogress=continue\n",
            now: start.addingTimeInterval(2.0)
        )
        try expectEqual(updates.count, 1)
        try expect(abs(updates[0].fraction - 0.25) < 0.001, "Expected 0.25 fraction")
        try expect(abs((updates[0].etaSeconds ?? -1) - 6.0) < 0.2, "Expected ~6s ETA")

        let endUpdates = parser.ingest(
            text: "out_time_us=20000000\nspeed=2.5x\nprogress=end\n",
            now: start.addingTimeInterval(8.0)
        )
        try expectEqual(endUpdates.count, 1)
        try expect(endUpdates[0].isFinalizing, "Expected isFinalizing on progress=end")
    }

    static func testE2EBalancedSilentOddRetina() async throws {
        let binaries = try FFmpegLocator.locate()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidE2E-Silent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let inputURL = tempDir.appendingPathComponent("Запись\u{00A0}экрана — Тест 2026 (пробелы).mov")
        try generateTestVideo(
            ffmpegURL: binaries.ffmpegURL,
            outputURL: inputURL,
            width: 2561,
            height: 1441,
            fps: 60,
            durationSeconds: 2,
            withAudio: false,
            highBitrateSource: true
        )

        let meta = try await FFprobeService.probe(url: inputURL, ffprobeURL: binaries.ffprobeURL)
        try expectEqual(meta.width, 2561)
        try expectEqual(meta.height, 1441)
        try expect(!meta.hasAudio, "Expected silent source")

        let runner = CompressionRunner()
        let recorder = ProgressRecorder()

        let result = try await runner.compress(
            jobID: UUID(),
            inputURL: inputURL,
            metadata: meta,
            preset: .balanced,
            binaries: binaries,
            moveOriginalToTrash: false
        ) { update in
            recorder.record(update)
        }

        try expect(FileManager.default.fileExists(atPath: inputURL.path(percentEncoded: false)), "Original must never be overwritten")
        try expectEqual(result.outputURL.lastPathComponent, "Запись\u{00A0}экрана — Тест 2026 (пробелы)_compressed.mp4")
        try expect(result.compressedSizeBytes > 0 && result.compressedSizeBytes < result.originalSizeBytes, "Expected significant compression")
        try expect(!recorder.updates.isEmpty, "Expected real-time -progress pipe:1 updates")
        try expect(try hasFastStartAtomOrder(at: result.outputURL), "Expected moov atom before mdat (+faststart)")

        let outMeta = try await FFprobeService.probe(url: result.outputURL, ffprobeURL: binaries.ffprobeURL)
        try expectEqual(outMeta.width, 2560, "Odd width safely truncated to even")
        try expectEqual(outMeta.height, 1440, "Odd height safely truncated to even")
        try expectEqual(outMeta.videoCodec, "h264")
        try expectEqual(outMeta.color.pixelFormat, "yuv420p")
        try expectEqual(outMeta.color.colorRange, "tv")
        try expectEqual(outMeta.color.colorSpace, "bt709")
        try expectEqual(outMeta.color.colorPrimaries, "bt709")
        try expectEqual(outMeta.color.colorTransfer, "bt709")
        try expect(abs((outMeta.frameRate ?? 0) - 60.0) < 1.5, "Expected 60 fps passthrough, got \(String(describing: outMeta.frameRate))")
        try expect(!outMeta.hasAudio, "Expected no audio stream")

        print("   Result: \(result.formattedSummary) · \(outMeta.summaryLine) · progress ticks: \(recorder.updates.count)")

        // Second run must produce _compressed_2.mp4 and keep _compressed.mp4 intact.
        let second = try await runner.compress(
            jobID: UUID(),
            inputURL: inputURL,
            metadata: meta,
            preset: .maxQuality,
            binaries: binaries,
            moveOriginalToTrash: false,
            onProgress: { _ in }
        )
        try expectEqual(second.outputURL.lastPathComponent, "Запись\u{00A0}экрана — Тест 2026 (пробелы)_compressed_2.mp4")
        try expect(FileManager.default.fileExists(atPath: result.outputURL.path(percentEncoded: false)), "First compressed file must stay untouched")
        print("   Collision check (CRF 20): \(second.outputURL.lastPathComponent) — \(second.formattedSummary)")
    }

    static func testE2EAudioAndWebLightweight() async throws {
        let binaries = try FFmpegLocator.locate()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidE2E-Web-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bigURL = tempDir.appendingPathComponent("Демо со звуком 1440p.mp4")
        try generateTestVideo(
            ffmpegURL: binaries.ffmpegURL,
            outputURL: bigURL,
            width: 2560,
            height: 1440,
            fps: 60,
            durationSeconds: 2,
            withAudio: true,
            highBitrateSource: false
        )
        let bigMeta = try await FFprobeService.probe(url: bigURL, ffprobeURL: binaries.ffprobeURL)
        try expect(bigMeta.hasAudio, "Expected audio in big source")

        let runner = CompressionRunner()
        let bigRes = try await runner.compress(
            jobID: UUID(),
            inputURL: bigURL,
            metadata: bigMeta,
            preset: .webLightweight,
            binaries: binaries,
            moveOriginalToTrash: false,
            onProgress: { _ in }
        )
        let bigOut = try await FFprobeService.probe(url: bigRes.outputURL, ffprobeURL: binaries.ffprobeURL)
        try expectEqual(bigOut.width, 1920)
        try expectEqual(bigOut.height, 1080)
        try expect((bigOut.frameRate ?? 99) <= 30.5, "Expected <= 30 fps, got \(String(describing: bigOut.frameRate))")
        try expect(bigOut.hasAudio && bigOut.audioCodec == "aac", "Expected AAC audio")
        print("   Web downscale: 2560×1440@60fps -> \(bigOut.width)×\(bigOut.height)@\(String(format: "%.1f", bigOut.frameRate ?? 0))fps · audio: \(bigOut.audioCodec ?? "-")")

        let smallURL = tempDir.appendingPathComponent("Маленькое 720p 24fps.mp4")
        try generateTestVideo(
            ffmpegURL: binaries.ffmpegURL,
            outputURL: smallURL,
            width: 1280,
            height: 720,
            fps: 24,
            durationSeconds: 2,
            withAudio: true,
            highBitrateSource: false
        )
        let smallMeta = try await FFprobeService.probe(url: smallURL, ffprobeURL: binaries.ffprobeURL)
        let smallRes = try await runner.compress(
            jobID: UUID(),
            inputURL: smallURL,
            metadata: smallMeta,
            preset: .webLightweight,
            binaries: binaries,
            moveOriginalToTrash: false,
            onProgress: { _ in }
        )
        let smallOut = try await FFprobeService.probe(url: smallRes.outputURL, ffprobeURL: binaries.ffprobeURL)
        try expectEqual(smallOut.width, 1280, "Must not upscale width")
        try expectEqual(smallOut.height, 720, "Must not upscale height")
        try expect(abs((smallOut.frameRate ?? 0) - 24.0) < 1.0, "Must not upsample 24fps to 30fps, got \(String(describing: smallOut.frameRate))")
        try expect(smallOut.hasAudio && smallOut.audioCodec == "aac", "Expected AAC audio")
        print("   Web no-upscale: 1280×720@24fps -> \(smallOut.width)×\(smallOut.height)@\(String(format: "%.1f", smallOut.frameRate ?? 0))fps")
    }

    static func testE2ECancellationCleanup() async throws {
        let binaries = try FFmpegLocator.locate()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidE2E-Cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let inputURL = tempDir.appendingPathComponent("Отмена теста.mov")
        try generateTestVideo(
            ffmpegURL: binaries.ffmpegURL,
            outputURL: inputURL,
            width: 1920,
            height: 1080,
            fps: 60,
            durationSeconds: 8,
            withAudio: false,
            highBitrateSource: false
        )
        let meta = try await FFprobeService.probe(url: inputURL, ffprobeURL: binaries.ffprobeURL)
        let runner = CompressionRunner()
        let jobID = UUID()

        let task = Task {
            try await runner.compress(
                jobID: jobID,
                inputURL: inputURL,
                metadata: meta,
                preset: .balanced,
                binaries: binaries,
                moveOriginalToTrash: false,
                onProgress: { _ in }
            )
        }

        try await Task.sleep(for: .milliseconds(250))
        runner.cancel(jobID: jobID)

        do {
            _ = try await task.value
            throw TestFailure(description: "Expected SlimVidError.cancelled, but compression completed")
        } catch SlimVidError.cancelled {
            // Expected!
        }

        // Verify zero temp files or partial _compressed.mp4 files remain in folder.
        let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path(percentEncoded: false))
        try expectEqual(contents, ["Отмена теста.mov"], "Expected clean folder with only original file after cancellation")
    }

    static func testE2EAudioOnlyExtraction() async throws {
        let binaries = try FFmpegLocator.locate()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidE2E-Audio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let withAudioURL = tempDir.appendingPathComponent("Запись\u{00A0}интервью.mov")
        try generateTestVideo(
            ffmpegURL: binaries.ffmpegURL,
            outputURL: withAudioURL,
            width: 1280,
            height: 720,
            fps: 30,
            durationSeconds: 2,
            withAudio: true,
            highBitrateSource: false
        )
        let meta = try await FFprobeService.probe(url: withAudioURL, ffprobeURL: binaries.ffprobeURL)
        let runner = CompressionRunner()

        let mp3Res = try await runner.compress(
            jobID: UUID(),
            inputURL: withAudioURL,
            metadata: meta,
            preset: .audioMP3,
            binaries: binaries,
            moveOriginalToTrash: false,
            onProgress: { _ in }
        )
        try expectEqual(mp3Res.outputURL.lastPathComponent, "Запись\u{00A0}интервью_audio.mp3")
        let mp3Meta = try await FFprobeService.probe(url: mp3Res.outputURL, ffprobeURL: binaries.ffprobeURL, allowAudioOnly: true)
        try expect(mp3Meta.hasAudio && mp3Meta.videoCodec == nil, "Expected audio-only MP3")
        try expectEqual(mp3Meta.audioCodec, "mp3")

        let m4aRes = try await runner.compress(
            jobID: UUID(),
            inputURL: withAudioURL,
            metadata: meta,
            preset: .audioM4A,
            binaries: binaries,
            moveOriginalToTrash: false,
            onProgress: { _ in }
        )
        try expectEqual(m4aRes.outputURL.lastPathComponent, "Запись\u{00A0}интервью_audio.m4a")
        let m4aMeta = try await FFprobeService.probe(url: m4aRes.outputURL, ffprobeURL: binaries.ffprobeURL, allowAudioOnly: true)
        try expect(m4aMeta.hasAudio && m4aMeta.videoCodec == nil, "Expected audio-only M4A")
        try expectEqual(m4aMeta.audioCodec, "aac")

        // Silent video must fail gracefully with SlimVidError.noAudioStream
        let silentURL = tempDir.appendingPathComponent("Без звука.mov")
        try generateTestVideo(
            ffmpegURL: binaries.ffmpegURL,
            outputURL: silentURL,
            width: 640,
            height: 360,
            fps: 30,
            durationSeconds: 1,
            withAudio: false,
            highBitrateSource: false
        )
        let silentMeta = try await FFprobeService.probe(url: silentURL, ffprobeURL: binaries.ffprobeURL)
        do {
            _ = try await runner.compress(
                jobID: UUID(),
                inputURL: silentURL,
                metadata: silentMeta,
                preset: .audioMP3,
                binaries: binaries,
                moveOriginalToTrash: false,
                onProgress: { _ in }
            )
            throw TestFailure(description: "Expected SlimVidError.noAudioStream for silent video")
        } catch SlimVidError.noAudioStream {
            // Expected!
        }

        print("   Extracted MP3 (\(SlimVidFormatters.fileSize(mp3Res.compressedSizeBytes)), \(mp3Meta.summaryLine)) & M4A (\(SlimVidFormatters.fileSize(m4aRes.compressedSizeBytes)), \(m4aMeta.summaryLine)) + verified silent guard")
    }

    static func testImageUpscalerLocator() async throws {
        let inst = try ImageUpscalerLocator.locate()
        try expect(FileManager.default.isExecutableFile(atPath: inst.binaryURL.path(percentEncoded: false)), "upscayl-bin must be executable")
        try expect(inst.availableModels.contains(.photo), "Expected ultrasharp-4x (photo) model")
        try expect(inst.availableModels.contains(.artUI), "Expected digital-art-4x (artUI) model")
        print("   Upscaler: \(inst.binaryURL.path) · models: \(inst.availableModels.map(\.modelName).joined(separator: ", "))")
    }

    static func testE2EImageUpscale() async throws {
        let upscaler = try ImageUpscalerLocator.locate()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidE2E-Upscale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let inputURL = tempDir.appendingPathComponent("Фото\u{00A0}теста — 2026.png")
        try generateTestPNG(at: inputURL, width: 200, height: 150)

        let meta = try ImageInspector.inspect(url: inputURL)
        try expectEqual(meta.width, 200)
        try expectEqual(meta.height, 150)

        let runner = ImageProcessorRunner()
        let rec2x = ImageProgressRecorder()
        let res2x = try await runner.process(
            jobID: UUID(),
            inputURL: inputURL,
            metadata: meta,
            preset: .upscale2x,
            model: .photo,
            upscaler: upscaler
        ) { rec2x.record($0) }

        try expectEqual(res2x.outputURL.lastPathComponent, "Фото\u{00A0}теста — 2026_upscaled_2x.png")
        try expectEqual(res2x.outputWidth, 400)
        try expectEqual(res2x.outputHeight, 300)
        try expect(!rec2x.updates.isEmpty, "Expected progress updates during 2x upscale")
        try expect(FileManager.default.fileExists(atPath: inputURL.path(percentEncoded: false)), "Original must remain untouched")

        // Second 2x run should collide cleanly to _upscaled_2x_2.png
        let res2xSecond = try await runner.process(
            jobID: UUID(),
            inputURL: inputURL,
            metadata: meta,
            preset: .upscale2x,
            model: .photo,
            upscaler: upscaler
        ) { _ in }
        try expectEqual(res2xSecond.outputURL.lastPathComponent, "Фото\u{00A0}теста — 2026_upscaled_2x_2.png")

        // 4x Art / UI model
        let res4x = try await runner.process(
            jobID: UUID(),
            inputURL: inputURL,
            metadata: meta,
            preset: .upscale4x,
            model: .artUI,
            upscaler: upscaler
        ) { _ in }
        try expectEqual(res4x.outputURL.lastPathComponent, "Фото\u{00A0}теста — 2026_upscaled_4x.png")
        try expectEqual(res4x.outputWidth, 800)
        try expectEqual(res4x.outputHeight, 600)

        print("   2× Photo: \(res2x.dimensionsTransitionText) (\(String(format: "%.2f", res2x.elapsedSeconds))s) · 4× Art/UI: \(res4x.dimensionsTransitionText) (\(String(format: "%.2f", res4x.elapsedSeconds))s)")
    }

    static func testE2EBackgroundRemoval() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidE2E-RemoveBG-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Use the project's real high-contrast AppIconSource.png or fallback synthetic subject
        let projectIcon = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/AppIconSource.png")
        let inputURL = tempDir.appendingPathComponent("Объект теста.png")
        if FileManager.default.fileExists(atPath: projectIcon.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: projectIcon, to: inputURL)
        } else {
            try generateTestPNG(at: inputURL, width: 512, height: 512)
        }

        let meta = try ImageInspector.inspect(url: inputURL)
        let runner = ImageProcessorRunner()
        let res = try await runner.process(
            jobID: UUID(),
            inputURL: inputURL,
            metadata: meta,
            preset: .removeBackground
        ) { _ in }

        try expectEqual(res.outputURL.lastPathComponent, "Объект теста_nobg.png")
        try expectEqual(res.outputWidth, meta.width)
        try expectEqual(res.outputHeight, meta.height)
        let outCG = try ImageInspector.loadOrientedCGImage(from: res.outputURL)
        try expect(ImageInspector.hasRealTransparency(cgImage: outCG), "Expected real transparent background pixels in _nobg.png")
        print("   Vision RemoveBG: \(res.outputDimensionsText) · PNG \(SlimVidFormatters.fileSize(res.outputSizeBytes)) (\(String(format: "%.2f", res.elapsedSeconds))s)")
    }

    static func testE2EImageCompression() async throws {
        let binaries = try FFmpegLocator.locate()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SlimVidE2E-ImgCompress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1) Heavy opaque photographic PNG (AppIconSource.png) -> compressed crisp JPG with huge savings
        let opaqueURL = tempDir.appendingPathComponent("Скриншот Retina.png")
        let projectIcon = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/AppIconSource.png")
        if FileManager.default.fileExists(atPath: projectIcon.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: projectIcon, to: opaqueURL)
        } else {
            try generateTestPNG(at: opaqueURL, width: 1280, height: 720)
        }

        let opaqueMeta = try ImageInspector.inspect(url: opaqueURL)
        let runner = ImageProcessorRunner()
        let opaqueRes = try await runner.process(
            jobID: UUID(),
            inputURL: opaqueURL,
            metadata: opaqueMeta,
            preset: .compressImage,
            ffmpegURL: binaries.ffmpegURL
        ) { _ in }

        try expectEqual(opaqueRes.outputURL.lastPathComponent, "Скриншот Retina_compressed.jpg")
        try expect(opaqueRes.outputSizeBytes < opaqueRes.originalSizeBytes, "Expected compressed JPG smaller than raw PNG")

        // 2) Transparent PNG must remain transparent PNG
        let alphaURL = tempDir.appendingPathComponent("Логотип прозрачный.png")
        try generateTestPNG(at: alphaURL, width: 400, height: 400, transparentBorder: true)
        let alphaMeta = try ImageInspector.inspect(url: alphaURL)
        let alphaRes = try await runner.process(
            jobID: UUID(),
            inputURL: alphaURL,
            metadata: alphaMeta,
            preset: .compressImage,
            ffmpegURL: binaries.ffmpegURL
        ) { _ in }
        try expectEqual(alphaRes.outputURL.lastPathComponent, "Логотип прозрачный_compressed.png")
        let outAlphaCG = try ImageInspector.loadOrientedCGImage(from: alphaRes.outputURL)
        try expect(ImageInspector.hasRealTransparency(cgImage: outAlphaCG), "Expected preserved transparency in compressed PNG")

        print("   Opaque PNG->JPG: \(SlimVidFormatters.fileSize(opaqueRes.originalSizeBytes)) → \(SlimVidFormatters.fileSize(opaqueRes.outputSizeBytes)) (\(opaqueRes.formattedChangeBadge)) · Transparent PNG preserved")
    }
}
