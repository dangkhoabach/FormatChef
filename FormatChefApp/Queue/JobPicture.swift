import FormatChefCore
import SwiftUI

/// A still of each film and a small copy of each picture, a few at a time.
@MainActor
final class Stills {
    static let shared = Stills()

    private let cache = NSCache<NSString, CGImage>()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init() { cache.countLimit = 400 }

    /// Of the pictures a film is made from, the first one.
    func still(of job: ConversionJob, info: MediaInfo, height: Int) async -> CGImage? {
        if let cover = job.options.sequence?.pictures.cover { return await still(of: cover, info: MediaInfo(kind: .image), height: height) }
        if let still = job.options.still { return if let file = still.file { await picture(file, height: height) } else { await cover(of: job.source, info: info) } }
        switch job.options.cover {
        case .none? where info.kind == .audio: return nil
        case .replace(let file) where info.kind == .audio: return await picture(file, height: height)
        default: return await picture(of: job.source, info: info, height: height)
        }
    }

    /// Of a song there is its cover to see.
    func picture(of file: URL, info: MediaInfo, height: Int) async -> CGImage? {
        info.kind == .audio ? await cover(of: file, info: info) : await still(of: file, info: info, height: height)
    }

    /// Of any kind: what kind it is has to be found out first.
    private func picture(_ file: URL, height: Int) async -> CGImage? {
        guard let info = try? await AppPaths.tools.inspect(file) else { return nil }
        return await still(of: file, info: info, height: height)
    }

    private func cover(of file: URL, info: MediaInfo) async -> CGImage? {
        guard info.coverIndex != nil else { return nil }
        return await picture("cover \(file.path)") { await AppPaths.tools.cover(of: file, info: info) }
    }

    func still(of file: URL, info: MediaInfo, height: Int) async -> CGImage? {
        await picture("\(height) \(file.path)") {
            if info.kind == .image { return await AppPaths.tools.smallCopy(of: file, info: info, longSide: height * 2) }
            // The first moments of a film are often black.
            let moment = min((info.duration ?? 0) * 0.1, 10)
            return await AppPaths.tools.frames(of: file, info: info, at: [moment], height: height).first?.image
        }
    }

    private func picture(_ name: String, _ make: () async -> CGImage?) async -> CGImage? {
        let key = name as NSString
        if let known = cache.object(forKey: key) { return known }
        await enter()
        defer { leave() }
        guard !Task.isCancelled else { return nil }
        let image = await make()
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    private func enter() async {
        if running >= 3 { await withCheckedContinuation { waiting.append($0) } } else { running += 1 }
    }

    private func leave() {
        // The place goes to the next in line, so `running` stays.
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}

struct JobPicture: View {
    let job: ConversionJob
    let size: CGSize
    @State private var image: CGImage?

    private struct Shown: Hashable {
        var job: UUID
        var isRead: Bool
        var still: StillPicture?
        var cover: CoverChoice?
    }

    var body: some View {
        ZStack {
            Theme.well
            if let image {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: job.info?.isDrawing == true ? .fit : .fill)
            } else if let info = job.info, info.kind == .audio || info.kind == .subtitles {
                Image(systemName: info.kind == .audio ? "waveform" : "captions.bubble").font(.system(size: size.height * 0.4)).foregroundStyle(Theme.accentText)
            } else if case .unusable = job.state {
                Image(systemName: "questionmark").font(.system(size: size.height * 0.35)).foregroundStyle(Theme.tertiaryText)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .background(alignment: .top) {
            // Many pictures, one behind the other.
            if job.isSequence, job.info != nil {
                ForEach([2, 1], id: \.self) { depth in
                    RoundedRectangle(cornerRadius: 9)
                        .fill(Theme.accentText.opacity(depth == 1 ? 0.6 : 0.3))
                        .frame(width: size.width - CGFloat(depth) * 9, height: size.height / 2)
                        .offset(y: CGFloat(depth) * -3.5)
                }
            }
        }
        .accessibilityHidden(true)
        // The details are read first.
        .task(id: Shown(job: job.id, isRead: job.info != nil, still: job.options.still, cover: job.options.cover)) {
            guard let info = job.info, info.kind != .subtitles else { return image = nil }
            image = await Stills.shared.still(of: job, info: info, height: Int(size.height) * 2)
        }
    }
}
