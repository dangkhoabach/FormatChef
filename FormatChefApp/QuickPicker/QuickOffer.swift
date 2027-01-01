import FormatChefCore
import SwiftUI

/// What a few files can be made into with one click: what every one of them takes, the usual things first.
struct QuickOffer: Equatable {
    struct Row: Equatable, Identifiable {
        enum Kind: CaseIterable { case video, underASize, audio, animation, image, frames, subtitles, own }

        var kind: Kind
        /// Shown as buttons.
        var presets: [Preset]
        /// Behind the one with the dots.
        var more: [Preset] = []
        var id: Kind { kind }

        var title: LocalizedStringKey {
            switch kind {
            case .video: "Video"
            case .underASize: "Under"
            case .audio: "Sound"
            case .animation: "Moving"
            case .image: "Pictures"
            case .frames: "Frames"
            case .subtitles: "Subtitles"
            case .own: "Yours"
            }
        }
    }

    /// Several files that become one new one, or one each.
    enum Together: Equatable {
        /// A film of the pictures, one after the other.
        case film
        /// The one picture, shown while each file of sound plays.
        case still(picture: URL, size: PixelSize, sounds: [URL])
    }

    /// What each kind among them gets when nothing is chosen.
    var usual: [MediaKind: Preset] = [:]
    var rows: [Row] = []
    var together: Together?

    /// The presets that are buttons, in this order.
    private static let first: Set<String> = [
        "plays-everywhere", "smaller", "smallest", "web", "mp3", "m4a", "flac", "wav", "gif", "animated-webp", "apng",
        "jpeg", "png", "heic", "webp", "avif", "pdf", "picture-every-second", "picture-of-each-scene", "srt", "vtt", "ass",
    ]

    init(_ files: [(file: URL, info: MediaInfo)], usual: (MediaKind) -> Preset, own: [Preset]) {
        let infos = files.map(\.info)
        for kind in Set(infos.map(\.kind)) { self.usual[kind] = usual(kind) }
        guard !infos.isEmpty else { return }
        let fits = { (preset: Preset) in infos.allSatisfy { preset.settings.accepts($0) } }
        let single = self.usual.count == 1 ? self.usual.values.first : nil
        for kind in Row.Kind.allCases {
            let all = (kind == .own ? own : Preset.builtIn.filter { Self.row(of: $0) == kind }).filter { fits($0) && $0.id != single?.id }
            let isOpen = { (preset: Preset) in kind == .own || preset.isUnderASize || Self.first.contains(preset.id) }
            if !all.isEmpty { rows.append(Row(kind: kind, presets: all.filter(isOpen), more: all.filter { !isOpen($0) })) }
        }
        let pictures = files.filter { $0.info.kind == .image }, sounds = files.filter { $0.info.kind == .audio }
        if pictures.count == files.count, files.count > 1 {
            together = .film
        } else if pictures.count == 1, sounds.count == files.count - 1, !sounds.isEmpty, let size = pictures[0].info.imageSize {
            together = .still(picture: pictures[0].file, size: size, sounds: sounds.map(\.file))
        }
    }

    private static func row(of preset: Preset) -> Row.Kind {
        if preset.isUnderASize { return .underASize }
        return switch PresetGroup(preset) { case .video: .video; case .audio: .audio; case .animation: .animation; case .image: .image; case .frames: .frames; case .subtitles: .subtitles }
    }
}

extension Preset {
    /// As short as it can be said beside others of its kind.
    @MainActor
    var shortTitle: String {
        let bundle = AppLocale.bundle
        return switch id {
        case "plays-everywhere": "MP4"
        case "smaller": String(localized: "Smaller", bundle: bundle)
        case "smallest": String(localized: "Smallest", bundle: bundle)
        case "web": "WebM"
        case "m4a": "M4A"
        case "animated-webp": "WebP"
        case "picture-every-second": String(localized: "Every second", bundle: bundle)
        case "picture-of-each-scene": String(localized: "Each scene", bundle: bundle)
        case _ where isUnderASize: limit.map { "\($0.number) \($0.unit)" } ?? title
        default: title
        }
    }
}
