import Foundation

/// Stateful parser for FFmpeg `-progress pipe:1` key=value streams.
/// Computes bounded progress fraction and EMA-smoothed ETA.
public final class ProgressParser: @unchecked Sendable {
    private let totalDurationSeconds: Double?
    private let startTime: Date
    private var lineBuffer = ""
    private var currentBlock: [String: String] = [:]
    private var smoothedSpeed: Double?

    public init(totalDurationSeconds: Double?, startTime: Date = Date()) {
        self.totalDurationSeconds = (totalDurationSeconds ?? 0) > 0 ? totalDurationSeconds : nil
        self.startTime = startTime
    }

    /// Consumes a raw UTF-8 chunk from stdout and returns any complete `ProgressUpdate` snapshots.
    public func ingest(data: Data, now: Date = Date()) -> [ProgressUpdate] {
        guard let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty else {
            return []
        }
        return ingest(text: chunk, now: now)
    }

    public func ingest(text: String, now: Date = Date()) -> [ProgressUpdate] {
        lineBuffer.append(text)
        var updates: [ProgressUpdate] = []

        while let newlineRange = lineBuffer.range(of: "\n") {
            let line = String(lineBuffer[..<newlineRange.lowerBound])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            lineBuffer.removeSubrange(..<newlineRange.upperBound)

            guard !line.isEmpty, let eqIndex = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            currentBlock[key] = value

            if key == "progress" {
                if let update = finalizeBlock(progressStatus: value, now: now) {
                    updates.append(update)
                }
                currentBlock.removeAll(keepingCapacity: true)
            }
        }

        return updates
    }

    private func finalizeBlock(progressStatus: String, now: Date) -> ProgressUpdate? {
        let outTimeSeconds = parseOutTimeSeconds(from: currentBlock) ?? 0
        let reportedSpeed = parseSpeed(from: currentBlock["speed"])
        let elapsed = max(0.05, now.timeIntervalSince(startTime))

        // Blend wall-clock throughput with FFmpeg's instantaneous speed for stable ETA.
        let instantSpeed: Double?
        if let reportedSpeed, reportedSpeed > 0.01 {
            instantSpeed = reportedSpeed
        } else if outTimeSeconds > 0.1, elapsed >= 0.4 {
            instantSpeed = outTimeSeconds / elapsed
        } else {
            instantSpeed = nil
        }

        if let instantSpeed {
            if let prev = smoothedSpeed {
                smoothedSpeed = 0.72 * prev + 0.28 * instantSpeed
            } else {
                smoothedSpeed = instantSpeed
            }
        }

        let isFinalizing = (progressStatus == "end")

        if let total = totalDurationSeconds, total > 0 {
            let rawFraction = outTimeSeconds / total
            let clamped = isFinalizing
                ? 0.99
                : min(0.99, max(0.0, rawFraction))

            let eta: Double?
            if isFinalizing {
                eta = 0
            } else if let speed = smoothedSpeed, speed > 0.01 {
                let remainingMedia = max(0.0, total - outTimeSeconds)
                eta = remainingMedia / speed
            } else {
                eta = nil
            }

            return ProgressUpdate(
                fraction: clamped,
                outTimeSeconds: outTimeSeconds,
                speed: smoothedSpeed ?? reportedSpeed,
                etaSeconds: eta,
                isFinalizing: isFinalizing
            )
        } else {
            return ProgressUpdate(
                fraction: isFinalizing ? 0.99 : 0.0,
                outTimeSeconds: outTimeSeconds,
                speed: smoothedSpeed ?? reportedSpeed,
                etaSeconds: nil,
                isFinalizing: isFinalizing
            )
        }
    }

    private func parseOutTimeSeconds(from block: [String: String]) -> Double? {
        // Prefer out_time_us (microseconds). Note: FFmpeg's out_time_ms is also in microseconds.
        if let usRaw = block["out_time_us"], usRaw != "N/A", let us = Double(usRaw), us >= 0 {
            return us / 1_000_000.0
        }
        if let timeStr = block["out_time"], timeStr != "N/A" {
            return FFprobeService.parseHMSDuration(timeStr)
        }
        if let msRaw = block["out_time_ms"], msRaw != "N/A", let us = Double(msRaw), us >= 0 {
            return us / 1_000_000.0
        }
        return nil
    }

    private func parseSpeed(from raw: String?) -> Double? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text != "N/A" else {
            return nil
        }
        if text.hasSuffix("x") || text.hasSuffix("X") {
            text.removeLast()
        }
        guard let value = Double(text), value.isFinite, value > 0 else {
            return nil
        }
        return value
    }
}
