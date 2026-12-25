import Foundation

/// Why a file could not be converted. The app puts it into words in the user's language; what
/// ffmpeg itself said stays in the job's log.
public enum ConversionFailure: Error, Hashable, Sendable {
    case cancelled
    /// Neither ffmpeg nor ImageIO can make sense of the file.
    case unreadable
    /// Playlists and manifests, which only point at other files.
    case pointsAtOtherFiles
    case sourceMissing
    case noVideo
    case noAudio
    /// "Only change the container" asked for a container that can't hold the file's codec.
    case containerCannotHold(codec: String, format: OutputFormat)
    /// Even the smallest picture came out larger than asked for.
    case cannotReachSize(bytes: Int64)
    case diskFull
    case cannotWrite(folder: String)
    /// The arguments of one's own can't be used.
    case arguments(ExtraArguments.Problem)
    /// The program that encodes ended with an error; its last line.
    case encoder(message: String)
    /// One of the bundled programs is not there.
    case toolMissing

    /// Reads the reason out of what ffmpeg wrote before it gave up.
    static func from(errorLines: [String]) -> ConversionFailure {
        let text = errorLines.joined(separator: "\n")
        if text.contains("No space left on device") { return .diskFull }
        if text.contains("Invalid data found when processing input"), !text.contains("Stream mapping") { return .unreadable }
        // The very last line only says that it failed, or how far it got.
        return .encoder(message: errorLines.last { line in
            !line.trimmingCharacters(in: .whitespaces).isEmpty && line != "Conversion failed!" && !line.hasPrefix("size=") && !line.hasPrefix("frame=")
        } ?? "")
    }
}
