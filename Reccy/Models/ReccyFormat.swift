import Foundation

/// Shared, locale-consistent formatting for file sizes, durations, timecodes,
/// and zoom/playback multipliers across Capture, Library, Editor, and Export.
nonisolated enum ReccyFormat {
    static func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func minuteSecond(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2)))
    }

    static func hourMinuteSecond(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 2)))
    }

    static func compactMinuteSecond(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    static func timecode(
        _ time: TimeInterval,
        includeHours: Bool = true,
        frameRate: Double? = nil
    ) -> String {
        let safeTime = max(0, time)
        let totalSeconds = Int(safeTime.rounded(.down))
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        let base = if includeHours || hours > 0 {
            String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        } else {
            String(format: "%02d:%02d", minutes, seconds)
        }
        guard let frameRate else { return base }
        let safeFrameRate = max(frameRate, 1)
        let frames = min(
            Int((safeTime - floor(safeTime)) * safeFrameRate),
            Int(safeFrameRate) - 1
        )
        return String(format: "%@:%02d", base, frames)
    }

    static func multiplier(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}
