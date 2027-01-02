import Foundation

/// Why a file could not be converted. The app puts it into words in the user's language; what
/// ffmpeg itself said stays in the job's log.
public enum ConversionFailure: Error, Hashable, Sendable {
    case cancelled
    /// Neither ffmpeg nor ImageIO can make sense of the file.
    case unreadable
    /// One of the pictures of a sequence is damaged or missing; its name.
    case picture(name: String)
    /// A film needs at least two; how many there are.
    case tooFewPictures(Int)
    /// The film has more or fewer frames than it should.
    case frames(written: Int, expected: Int)
    /// None of the film's frames is among those asked for.
    case noFrames
    /// Taking pictures out of the film writes so much that somebody has to agree first.
    case needsConfirmation(files: Int?, bytes: Int64?)
    /// The pictures would need more than the disk has left.
    case noRoom(needed: Int64, free: Int64)
    /// Playlists and manifests, which only point at other files.
    case pointsAtOtherFiles
    case sourceMissing
    case noVideo
    case noAudio
    /// No subtitles, or only pictures of text.
    case noSubtitles
    /// "Only change the container" asked for a container that can't hold the file's codec.
    case containerCannotHold(codec: String, format: OutputFormat)
    /// Even the smallest picture of a film came out larger than asked for.
    case cannotReachSize(bytes: Int64)
    /// The same of a picture, which has nothing to cut shorter or leave out.
    case pictureCannotReachSize(bytes: Int64)
    case diskFull
    case cannotWrite(folder: String)
    /// The arguments of one's own can't be used.
    case arguments(ExtraArguments.Problem)
    /// The program that encodes ended with an error; its last line.
    case encoder(message: String)
    /// One of the bundled programs is not there.
    case toolMissing

    /// Reads the reason out of what ffmpeg, or another of the programs, wrote before it gave up.
    static func from(errorLines: [String], status: Int32) -> ConversionFailure {
        let text = errorLines.joined(separator: "\n")
        if text.contains("No space left on device") { return .diskFull }
        if text.contains("Invalid data found when processing input"), !text.contains("Stream mapping") { return .unreadable }
        // What comes after the reason: that it failed, which parts of ffmpeg stopped for it, how far it got, and what was written until then.
        let afterwards = ["Conversion failed!", "Task finished with error", "Terminating thread with", "Starting second pass", "muxing overhead", "Qavg:"]
        let reason = errorLines.last { line in
            !line.allSatisfy(\.isWhitespace) && !line.hasPrefix("size=") && !line.hasPrefix("frame=") && !afterwards.contains(where: line.contains)
        } ?? ""
        // One that crashed has no reason to tell: its number says more than what it was doing at the time.
        let isTold = reason.contains(/error|fail|invalid|unable|unknown|unsupported|can(no|')t|could ?n[o']t|not |no such/.ignoresCase())
        return .encoder(message: isTold ? reason : [reason, "(\(status))"].filter { !$0.isEmpty }.joined(separator: " "))
    }
}
