import Foundation

/// How the colours of pictures become those of a film. The pictures are in sRGB when they reach ffmpeg.
enum ColorRules {
    /// Said outright at every size: a film that doesn't say how its colours are coded is taken for another one by some players.
    static let filmLabel = "setparams=colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1:range=tv"

    /// From red, green and blue to what the encoder takes. Left alone, ffmpeg would code them as BT.601.
    static func film(from pixels: FrameShape.Pixels, to pixelFormat: String) -> [String] {
        switch pixels {
        // Coded that way already.
        case .nv12: [filmLabel]
        case .bgra: ["scale=out_color_matrix=bt709:out_range=tv", "format=\(pixelFormat)", filmLabel]
        }
    }

    /// WebP has no label for its colours: they are always BT.601.
    static let webP = "scale=out_color_matrix=bt601:out_range=tv"

    /// The way a film's colours are coded, when it is one of those the exact filter knows. That filter takes neither other kinds of pixels nor odd sizes.
    static func matrix(of video: VideoStream, size: PixelSize) -> String? {
        guard video.pixelFormat.hasPrefix("yuv"), !video.hasAlpha, size.width % 2 == 0, size.height % 2 == 0 else { return nil }
        // HDR has become BT.709 by then, and so has a film in HD that doesn't say.
        if video.isHDR || video.isUnlabelledHD { return "bt709" }
        guard let space = video.colorSpace else { return nil }
        // Smaller films that don't say are BT.601.
        if space == "unknown" { return "smpte170m" }
        return ["bt709", "smpte170m", "bt470bg", "smpte240m", "bt2020nc"].contains(space) ? space : nil
    }

    /// From a film to a picture of it. `isTouched` when filters of one's own came before: what they make of the colours and the size nobody knows.
    static func picture(_ format: OutputFormat, of video: VideoStream, size: PixelSize, isDeep: Bool, isTouched: Bool) -> [String] {
        let hasAlpha = video.hasAlpha, matrix = isTouched ? nil : matrix(of: video, size: size)
        // Films have colours at half the size, and ffmpeg's quick way of enlarging them leaves steps along edges. Enlarged first, with four bits more,
        // they come out as exact as they can be, in two thirds of the time that its exact way takes.
        let exact = !isTouched && video.pixelFormat.hasPrefix("yuv") ? ["scale", "format=\(hasAlpha ? "yuva444p12le" : "yuv444p12le")", "scale=flags=full_chroma_int"] : ["scale=flags=accurate_rnd+full_chroma_int"]
        switch format {
        // JPEG has no label for its colours either, and uses all values.
        case .jpeg: return bt601(from: matrix, range: "pc", hasAlpha: false) + ["format=yuvj420p"]
        case .webp: return bt601(from: matrix, range: "tv", hasAlpha: hasAlpha) + ["format=\(hasAlpha ? "yuva420p" : "yuv420p")"]
        case .tiff: return exact + ["format=\(isDeep ? hasAlpha ? "rgba64le" : "rgb48le" : hasAlpha ? "rgba" : "rgb24")"]
        // A PNG would say that it has the film's curve, and be shown darker or lighter than the film.
        default: return exact + ["format=\(isDeep ? hasAlpha ? "rgba64be" : "rgb48be" : hasAlpha ? "rgba" : "rgb24")", "setparams=color_trc=iec61966-2-1"]
        }
    }

    /// The usual filter cuts off where it should round, which puts colours off by up to 5 of 255. Only the coding changes here:
    /// the primaries and the curve are given as the same on both sides.
    private static func bt601(from matrix: String?, range: String, hasAlpha: Bool) -> [String] {
        if let matrix { return ["colorspace=ispace=\(matrix):iprimaries=bt709:itrc=bt709:space=smpte170m:primaries=bt709:trc=bt709:range=\(range):format=yuv420p"] }
        // The long way round, with two bits more in between, takes twice the time.
        return ["scale=out_color_matrix=bt601:out_range=\(range):flags=accurate_rnd", "format=\(hasAlpha ? "yuva420p10le" : "yuv420p10le")", "scale=flags=accurate_rnd"]
    }
}
