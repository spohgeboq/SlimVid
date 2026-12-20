import Foundation

/// Thread-safe generator for collision-free output paths and sibling temporary paths.
/// Preserves original directories, Cyrillic characters, spaces, and non-breaking spaces (\u00a0, \u202f).
public final class OutputPathResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var reservedPaths: Set<String> = []

    public init() {}

    /// Computes a unique output URL (`<stem><suffix>.<ext>`, `<stem><suffix>_2.<ext>`, ...)
    /// in `outputDirectory` (defaulting to the input file's directory) and optionally reserves it.
    public func resolveUniqueOutputURL(
        for inputURL: URL,
        outputDirectory: URL? = nil,
        outputStem: String? = nil,
        suffix: String = "_compressed",
        fileExtension: String = "mp4",
        reserve: Bool = true,
        fileManager: FileManager = .default
    ) -> URL {
        lock.lock()
        defer { lock.unlock() }

        let directory = outputDirectory ?? inputURL.deletingLastPathComponent()
        let stem = outputStem ?? inputURL.deletingPathExtension().lastPathComponent
        let inputStandardized = inputURL.standardizedFileURL.path

        var attempt = 1
        while true {
            let fileName: String
            if attempt == 1 {
                fileName = "\(stem)\(suffix).\(fileExtension)"
            } else {
                fileName = "\(stem)\(suffix)_\(attempt).\(fileExtension)"
            }
            let candidate = directory.appendingPathComponent(fileName, isDirectory: false)
            let candidatePath = candidate.standardizedFileURL.path

            let existsOnDisk = fileManager.fileExists(atPath: candidatePath)
            let isSameAsInput = candidatePath == inputStandardized
            let isReserved = reservedPaths.contains(candidatePath)

            if !existsOnDisk && !isSameAsInput && !isReserved {
                if reserve {
                    reservedPaths.insert(candidatePath)
                }
                return candidate
            }
            attempt += 1
        }
    }

    public func releaseReservation(for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        reservedPaths.remove(url.standardizedFileURL.path)
    }

    /// Creates a hidden temporary file path in the target directory so final rename is atomic
    /// on the same filesystem and Finder never exposes half-written output files.
    public func makeTemporaryOutputURL(
        for inputURL: URL,
        outputDirectory: URL? = nil,
        fileExtension: String = "mp4",
        jobID: UUID
    ) -> URL {
        let directory = outputDirectory ?? inputURL.deletingLastPathComponent()
        let shortID = jobID.uuidString.prefix(8).lowercased()
        return directory.appendingPathComponent(".slimvid_tmp_\(shortID).\(fileExtension)", isDirectory: false)
    }

    /// Atomically moves `temporaryURL` into a guaranteed non-overwriting final destination URL.
    public func finalizeOutput(
        from temporaryURL: URL,
        preferredDestination: URL,
        inputURL: URL,
        outputDirectory: URL? = nil,
        outputStem: String? = nil,
        suffix: String = "_compressed",
        fileExtension: String = "mp4",
        fileManager: FileManager = .default
    ) throws -> URL {
        lock.lock()
        defer { lock.unlock() }

        let preferredPath = preferredDestination.standardizedFileURL.path
        let inputPath = inputURL.standardizedFileURL.path

        let finalURL: URL
        if !fileManager.fileExists(atPath: preferredPath) && preferredPath != inputPath {
            finalURL = preferredDestination
        } else {
            let directory = outputDirectory ?? inputURL.deletingLastPathComponent()
            let stem = outputStem ?? inputURL.deletingPathExtension().lastPathComponent
            var attempt = 2
            var resolved = directory.appendingPathComponent("\(stem)\(suffix)_\(attempt).\(fileExtension)", isDirectory: false)
            while fileManager.fileExists(atPath: resolved.standardizedFileURL.path)
                    || resolved.standardizedFileURL.path == inputPath
                    || reservedPaths.contains(resolved.standardizedFileURL.path) {
                attempt += 1
                resolved = directory.appendingPathComponent("\(stem)\(suffix)_\(attempt).\(fileExtension)", isDirectory: false)
            }
            finalURL = resolved
        }

        try fileManager.moveItem(at: temporaryURL, to: finalURL)
        reservedPaths.remove(preferredPath)
        reservedPaths.remove(finalURL.standardizedFileURL.path)
        return finalURL
    }
}
