import Foundation
import Testing
@testable import FormatChefCore

@Suite(.enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct BundledToolsTests {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../..").standardizedFileURL

    func lines(_ tool: URL, _ argument: String) async throws -> [String] {
        let lines = Lines()
        let exit = try await ToolProcess(tool, arguments: ["-hide_banner", argument]) { lines.append($0) }.run()
        return lines.all + exit.errorLines
    }

    @Test func neitherToolHasPartsThatMayNotBeShipped() async throws {
        for tool in [tools.ffmpeg, tools.ffprobe] {
            let configuration = try await lines(tool, "-buildconf").joined(separator: " ")
            #expect(configuration.contains("--disable-network"))
            for part in ["--enable-gpl", "--enable-nonfree", "--enable-version3", "libx264", "libx265"] { #expect(!configuration.contains(part), "\(part)") }
        }
    }

    @Test func neitherToolCanReachTheNetwork() async throws {
        for tool in [tools.ffmpeg, tools.ffprobe] {
            let protocols = Set(try await lines(tool, "-protocols").map { $0.trimmingCharacters(in: .whitespaces) })
            #expect(protocols.contains("file"))
            #expect(protocols.isDisjoint(with: ["http", "https", "tcp", "udp", "tls", "ftp", "rtmp", "rtp", "srtp", "unix", "sctp", "gopher"]))
        }
    }

    @Test func formatsThatPointAtOtherFilesAreLeftOut() async throws {
        let names = Set(try await lines(tools.ffmpeg, "-demuxers").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) })
        #expect(names.contains("matroska,webm"))
        #expect(names.isDisjoint(with: ["hls", "dash", "concat", "imf", "sdp"]))
    }

    /// Every library pinned in media-pins.sh has its licence in the notices the app ships.
    @Test func everyLibraryIsCredited() throws {
        let pins = try String(contentsOf: root.appendingPathComponent("scripts/media-pins.sh"), encoding: .utf8)
        let notices = try String(contentsOf: root.appendingPathComponent("THIRD-PARTY-NOTICES.md"), encoding: .utf8)
        let versions = pins.split(separator: "\n").filter { $0.contains("_VERSION=") }.compactMap { $0.split(separator: "\"").dropFirst().first }
        #expect(versions.count == 11)
        for version in versions { #expect(notices.contains(version), "\(version)") }
    }
}
