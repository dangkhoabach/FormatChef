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
}
