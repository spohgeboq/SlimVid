import Foundation

public enum FFmpegLocator {
    public static let defaultCandidateDirectories: [String] = [
        "/opt/homebrew/opt/ffmpeg-full/bin",
        "/opt/homebrew/bin",
        "/usr/local/bin"
    ]

    public static func locate(
        candidateDirectories: [String] = defaultCandidateDirectories,
        fileManager: FileManager = .default
    ) throws -> FFmpegBinaries {
        var searched: [String] = []

        // First look for a matched pair in the same directory (preferred).
        for dir in candidateDirectories {
            let ffmpegPath = (dir as NSString).appendingPathComponent("ffmpeg")
            let ffprobePath = (dir as NSString).appendingPathComponent("ffprobe")
            searched.append(ffmpegPath)

            if fileManager.isExecutableFile(atPath: ffmpegPath),
               fileManager.isExecutableFile(atPath: ffprobePath) {
                return FFmpegBinaries(
                    ffmpegURL: URL(fileURLWithPath: ffmpegPath),
                    ffprobeURL: URL(fileURLWithPath: ffprobePath)
                )
            }
        }

        // Fallback: resolve ffmpeg and ffprobe independently if installed across locations.
        let ffmpegPath = candidateDirectories
            .map { ($0 as NSString).appendingPathComponent("ffmpeg") }
            .first { fileManager.isExecutableFile(atPath: $0) }
        let ffprobePath = candidateDirectories
            .map { ($0 as NSString).appendingPathComponent("ffprobe") }
            .first { fileManager.isExecutableFile(atPath: $0) }

        if let ffmpegPath, let ffprobePath {
            return FFmpegBinaries(
                ffmpegURL: URL(fileURLWithPath: ffmpegPath),
                ffprobeURL: URL(fileURLWithPath: ffprobePath)
            )
        }

        throw SlimVidError.binariesNotFound(searchedPaths: searched)
    }

    public static func readVersionSummary(for binaries: FFmpegBinaries) async -> String? {
        let process = Process()
        process.executableURL = binaries.ffmpegURL
        process.arguments = ["-version"]

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()

        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8),
                  let firstLine = text.split(whereSeparator: \.isNewline).first else {
                return nil
            }
            // e.g. "ffmpeg version 9.1 Copyright ..." -> "ffmpeg 9.1"
            let parts = firstLine.split(separator: " ")
            if parts.count >= 3 {
                let isFull = binaries.ffmpegURL.path.contains("ffmpeg-full")
                let label = isFull ? "ffmpeg-full" : "ffmpeg"
                return "\(label) \(parts[2])"
            }
            return String(firstLine)
        } catch {
            return nil
        }
    }
}
