import Foundation

public enum FFprobeService {
    private struct ProbeOutput: Decodable {
        let streams: [ProbeStream]?
        let format: ProbeFormat?
    }

    private struct ProbeFormat: Decodable {
        let duration: String?
        let size: String?
        let tags: [String: String]?
    }

    private struct ProbeStream: Decodable {
        let index: Int?
        let codecType: String?
        let codecName: String?
        let width: Int?
        let height: Int?
        let avgFrameRate: String?
        let rFrameRate: String?
        let duration: String?
        let pixFmt: String?
        let colorRange: String?
        let colorSpace: String?
        let colorTransfer: String?
        let colorPrimaries: String?
        let disposition: ProbeDisposition?
        let tags: [String: String]?
        let sideDataList: [ProbeSideData]?

        enum CodingKeys: String, CodingKey {
            case index
            case codecType = "codec_type"
            case codecName = "codec_name"
            case width
            case height
            case avgFrameRate = "avg_frame_rate"
            case rFrameRate = "r_frame_rate"
            case duration
            case pixFmt = "pix_fmt"
            case colorRange = "color_range"
            case colorSpace = "color_space"
            case colorTransfer = "color_transfer"
            case colorPrimaries = "color_primaries"
            case disposition
            case tags
            case sideDataList = "side_data_list"
        }
    }

    private struct ProbeDisposition: Decodable {
        let attachedPic: Int?

        enum CodingKeys: String, CodingKey {
            case attachedPic = "attached_pic"
        }
    }

    private struct ProbeSideData: Decodable {
        let rotation: Double?
    }

    public static func probe(
        url: URL,
        ffprobeURL: URL,
        allowAudioOnly: Bool = false
    ) async throws -> VideoMetadata {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.isReadableFile(atPath: path) else {
            throw SlimVidError.invalidInputFile(url.lastPathComponent)
        }

        let fileSizeBytes: Int64 = {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                return Int64(size)
            }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                return size.int64Value
            }
            return 0
        }()

        let (exitCode, stdoutData, stderrData) = try await runProcessCollectingOutput(
            executableURL: ffprobeURL,
            arguments: [
                "-v", "error",
                "-print_format", "json",
                "-show_format",
                "-show_streams",
                "-i", path
            ]
        )

        guard exitCode == 0 else {
            let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
            throw SlimVidError.ffprobeFailed(code: exitCode, stderr: stderrText)
        }

        return try parseJSON(
            stdoutData,
            fileName: url.lastPathComponent,
            fallbackFileSize: fileSizeBytes,
            allowAudioOnly: allowAudioOnly
        )
    }

    internal static func parseJSON(
        _ data: Data,
        fileName: String,
        fallbackFileSize: Int64,
        allowAudioOnly: Bool = false
    ) throws -> VideoMetadata {
        let decoded = try JSONDecoder().decode(ProbeOutput.self, from: data)
        let streams = decoded.streams ?? []

        let videoStreams = streams.filter { $0.codecType == "video" }
        let audioStreams = streams.filter { $0.codecType == "audio" }
        let hasAudio = !audioStreams.isEmpty
        let sizeBytes = decoded.format?.size.flatMap(Int64.init) ?? fallbackFileSize

        if videoStreams.isEmpty {
            if allowAudioOnly && hasAudio {
                let duration = parseDuration(format: decoded.format, stream: audioStreams.first)
                return VideoMetadata(
                    durationSeconds: duration,
                    width: 0,
                    height: 0,
                    displayWidth: 0,
                    displayHeight: 0,
                    frameRate: nil,
                    hasAudio: true,
                    videoStreamOrdinal: 0,
                    videoCodec: nil,
                    audioCodec: audioStreams.first?.codecName,
                    color: ColorMetadata(),
                    fileSizeBytes: sizeBytes > 0 ? sizeBytes : fallbackFileSize
                )
            }
            throw SlimVidError.noVideoStream(fileName)
        }

        // Prefer first non-attached-picture video stream.
        let chosenPair: (offset: Int, element: ProbeStream)
        if let realVideo = videoStreams.enumerated().first(where: { ($0.element.disposition?.attachedPic ?? 0) == 0 }) {
            chosenPair = realVideo
        } else {
            chosenPair = (0, videoStreams[0])
        }

        let video = chosenPair.element

        let rawWidth = video.width ?? 0
        let rawHeight = video.height ?? 0
        let rotation = extractRotationDegrees(from: video)
        let isTransposed = abs(rotation) % 180 == 90
        let displayWidth = isTransposed ? rawHeight : rawWidth
        let displayHeight = isTransposed ? rawWidth : rawHeight

        let duration = parseDuration(format: decoded.format, stream: video)
        let fps = parseFrameRate(video.avgFrameRate) ?? parseFrameRate(video.rFrameRate)

        let color = ColorMetadata(
            colorRange: normalizeTag(video.colorRange),
            colorSpace: normalizeTag(video.colorSpace),
            colorPrimaries: normalizeTag(video.colorPrimaries),
            colorTransfer: normalizeTag(video.colorTransfer),
            pixelFormat: normalizeTag(video.pixFmt)
        )

        return VideoMetadata(
            durationSeconds: duration,
            width: rawWidth,
            height: rawHeight,
            displayWidth: displayWidth,
            displayHeight: displayHeight,
            frameRate: fps,
            hasAudio: hasAudio,
            videoStreamOrdinal: chosenPair.offset,
            videoCodec: video.codecName,
            audioCodec: audioStreams.first?.codecName,
            color: color,
            fileSizeBytes: sizeBytes > 0 ? sizeBytes : fallbackFileSize
        )
    }

    private static func normalizeTag(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.lowercased() != "unknown",
              trimmed.lowercased() != "reserved" else {
            return nil
        }
        return trimmed
    }

    private static func extractRotationDegrees(from stream: ProbeStream) -> Int {
        if let sideData = stream.sideDataList {
            for item in sideData {
                if let rot = item.rotation {
                    return Int(rot.rounded())
                }
            }
        }
        if let tagRotate = stream.tags?["rotate"], let value = Double(tagRotate) {
            return Int(value.rounded())
        }
        return 0
    }

    private static func parseDuration(format: ProbeFormat?, stream: ProbeStream?) -> Double? {
        if let str = format?.duration, let value = Double(str), value.isFinite, value > 0 {
            return value
        }
        if let str = stream?.duration, let value = Double(str), value.isFinite, value > 0 {
            return value
        }
        // MKV / WebM often store duration in stream or format tags as HH:MM:SS.nnnnnnnnn
        let candidateTags = [stream?.tags, format?.tags].compactMap { $0 }
        for tags in candidateTags {
            for (key, value) in tags where key.uppercased().hasPrefix("DURATION") {
                if let parsed = parseHMSDuration(value), parsed > 0 {
                    return parsed
                }
            }
        }
        return nil
    }

    internal static func parseHMSDuration(_ value: String) -> Double? {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]),
              let m = Double(parts[1]),
              let s = Double(parts[2]) else {
            return nil
        }
        let total = h * 3600 + m * 60 + s
        return total.isFinite && total > 0 ? total : nil
    }

    internal static func parseFrameRate(_ fraction: String?) -> Double? {
        guard let raw = fraction?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw != "0/0" else {
            return nil
        }
        let parts = raw.split(separator: "/")
        if parts.count == 2,
           let num = Double(parts[0]),
           let den = Double(parts[1]),
           den > 0, num > 0 {
            let result = num / den
            // Guard against bogus 90000/1 timebase values reported as r_frame_rate on some streams.
            return (result > 0.1 && result <= 480) ? result : nil
        }
        if let value = Double(raw), value > 0.1, value <= 480 {
            return value
        }
        return nil
    }

    private static func runProcessCollectingOutput(
        executableURL: URL,
        arguments: [String]
    ) async throws -> (Int32, Data, Data) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let queue = DispatchQueue(label: "com.slimvid.ffprobe.io")
            let stdoutBox = DataAccumulator()
            let stderrBox = DataAccumulator()

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    queue.sync { stdoutBox.append(chunk) }
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    queue.sync { stderrBox.append(chunk) }
                }
            }

            process.terminationHandler = { terminatedProcess in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                let (outData, errData) = queue.sync { () -> (Data, Data) in
                    if !remainingOut.isEmpty { stdoutBox.append(remainingOut) }
                    if !remainingErr.isEmpty { stderrBox.append(remainingErr) }
                    return (stdoutBox.data, stderrBox.data)
                }

                try? stdoutPipe.fileHandleForReading.close()
                try? stderrPipe.fileHandleForReading.close()

                continuation.resume(returning: (terminatedProcess.terminationStatus, outData, errData))
            }

            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}

private final class DataAccumulator: @unchecked Sendable {
    var data = Data()
    func append(_ chunk: Data) {
        data.append(chunk)
    }
}
