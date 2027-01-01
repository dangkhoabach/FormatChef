import Foundation

/// Finds the best picture that stays under a size.
enum PictureSize {
    /// Below this a smaller picture looks better than a worse one.
    static let worst = 50
    static let usual = 80
    static let best = 95

    /// `attempt` writes the picture at a quality, and at a share of its width and height. Nil when nothing gets under the limit.
    static func fit(under limit: Int64, isLossless: Bool, attempt: (_ quality: Int, _ scale: Double) async throws -> Data) async throws -> Data? {
        var scale = 1.0
        for _ in 0..<12 {
            let (fitting, smallest) = try await isLossless ? only(limit, attempt(best, scale)) : bestQuality(under: limit) { try await attempt($0, scale) }
            if let fitting { return fitting }
            // Bytes follow the area, roughly; small pictures need a few more for each pixel.
            scale *= min(0.92, max(0.1, (Double(limit) / Double(smallest)).squareRoot() * 0.97))
        }
        return nil
    }

    private static func only(_ limit: Int64, _ data: Data) -> (Data?, smallest: Int) { (data.count <= limit ? data : nil, data.count) }

    /// Halves the range of qualities until nothing better fits, or what was found takes nearly all there is.
    private static func bestQuality(under limit: Int64, attempt: (Int) async throws -> Data) async throws -> (Data?, smallest: Int) {
        // First whether the limit matters at all, as it doesn't for many pictures.
        var found = try await attempt(usual), low = usual, high = best
        if found.count <= limit {
            let largest = try await attempt(best)
            if largest.count <= limit { return (largest, largest.count) }
        } else {
            found = try await attempt(worst)
            guard found.count <= limit else { return (nil, found.count) }
            (low, high) = (worst, usual)
        }
        while high - low > 1, Double(found.count) < Double(limit) * 0.96 {
            try Task.checkCancellationAsFailure()
            let middle = (low + high) / 2, data = try await attempt(middle)
            if data.count <= limit { (found, low) = (data, middle) } else { high = middle }
        }
        return (found, found.count)
    }
}
