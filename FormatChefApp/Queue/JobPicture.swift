import FormatChefCore
import ImageIO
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
        guard let cover = job.options.sequence?.pictures.cover else { return await still(of: job.source, info: info, height: height) }
        return await still(of: cover, info: MediaInfo(kind: .image), height: height)
    }

    func still(of file: URL, info: MediaInfo, height: Int) async -> CGImage? {
        let key = "\(height) \(file.path)" as NSString
        if let known = cache.object(forKey: key) { return known }
        await enter()
        defer { leave() }
        guard !Task.isCancelled else { return nil }
        let image: CGImage?
        if info.kind == .image {
            image = await Task.detached { Self.smallCopy(of: file, height: height) }.value
        } else {
            // The first moments of a film are often black.
            let moment = min((info.duration ?? 0) * 0.1, 10)
            image = await AppPaths.tools.frames(of: file, info: info, at: [moment], height: height).first?.image
        }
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

    nonisolated private static func smallCopy(of file: URL, height: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: height * 2, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

struct JobPicture: View {
    let job: ConversionJob
    let size: CGSize
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Theme.well
            if let image {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
            } else if let info = job.info, info.kind == .audio {
                Image(systemName: "waveform").font(.system(size: size.height * 0.4)).foregroundStyle(Theme.accentText)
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
        .task(id: "\(job.id) \(job.info != nil)") {
            guard let info = job.info, info.kind != .audio else { return image = nil }
            image = await Stills.shared.still(of: job, info: info, height: Int(size.height) * 2)
        }
    }
}
