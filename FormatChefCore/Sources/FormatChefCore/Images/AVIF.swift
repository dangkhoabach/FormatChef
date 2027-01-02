import CoreGraphics
import Foundation

/// AVIF on a Mac that reads it but doesn't write it, which is every macOS before 26. The AV1 encoder in ffmpeg makes the picture,
/// and the file around it is put together here: the one ffmpeg writes has no place for what is see-through, a colour profile or the details.
enum AVIF {
    /// What ffmpeg is told, up to the name of the file it writes, and what goes into the file beside the picture.
    struct Parts: Sendable {
        var colour: [String]
        /// What is see-through, as a second picture of greys.
        var alpha: [String]?
        /// Of colours that have no name of their own in the file.
        var profile: Data?
        var details: [(key: String, data: Data)]
        var size: PixelSize
        /// Stored lying on its side, with a word in the file to show it upright.
        var isTurned = false
        /// The part to show of what the encoder was given, when that has rows added to it.
        var shown: PixelSize?
        /// What the encoder takes while it works, in bytes.
        var memory = 0
    }

    /// The largest picture the encoder takes.
    private static let limit = PixelSize(16384, 8704)

    /// The fewest rows it takes: with fewer it fails, or ends without a word.
    private static let rows = 4

    /// How often a picture of so many rows goes in, one below the other, to have that many.
    private static func copies(_ height: Int) -> Int { (rows + height - 1) / height }

    /// What the encoders of all pictures may use at a time: large ones wait for each other, small ones work side by side.
    static let memory = MemoryBudget(Int(ProcessInfo.processInfo.physicalMemory / 4))

    /// The encoder tells about itself in many lines otherwise.
    static let environment = ["SVT_LOG": "1"]

    /// How the colours are named in the file: those it knows by a number, as the web and the phones use.
    private static func names(of space: CGColorSpace) -> (primaries: String, transfer: String, matrix: String)? {
        let known: [CFString: (String, String, String)] = [
            CGColorSpace.sRGB: ("bt709", "iec61966-2-1", "bt709"), CGColorSpace.displayP3: ("smpte432", "iec61966-2-1", "bt709"),
            CGColorSpace.itur_2100_PQ: ("bt2020", "smpte2084", "bt2020"), CGColorSpace.itur_2100_HLG: ("bt2020", "arib-std-b67", "bt2020"),
        ]
        return space.name.flatMap { known[$0] }
    }

    /// Writes the pixels to the folder. They stay in the picture's own colours where the file can say which those are.
    static func parts(of picture: ImageConverter.Picture, settings: ImageSettings, in folder: URL) throws -> Parts {
        let image = picture.image
        var space = CGColorSpace(name: CGColorSpace.sRGB)!, profile: Data?
        if let own = image.colorSpace, own.model == .rgb, !CGColorSpaceUsesExtendedRange(own) {
            if names(of: own) != nil { space = own } else if let data = own.copyICCData() as Data? { (space, profile) = (own, data) }
        }
        let file = try ImageConverter.writePixels(of: image, in: space, to: folder)
        let named = names(of: space), matrix = named?.matrix ?? "bt709"
        let isBright = ["smpte2084", "arib-std-b67"].contains(named?.transfer ?? "")
        let format = image.bitsPerComponent > 8 || isBright ? "yuv420p10le" : "yuv420p"
        // About as large as what macOS writes at the same number.
        let rate = max(1, (100 - settings.quality) * 3 / 5)
        // One that is too tall, such as a whole web page, fits when it lies on its side.
        let isTurned = image.height > limit.height && image.height <= limit.width && image.width <= limit.height
        let start = ["-nostdin", "-v", "error", "-y", "-i", file.path, "-frames:v", "1"], turn = isTurned ? "transpose=clock," : ""
        // A line or a strip goes in with itself once more below it, and the file says which part is the picture, the way macOS does for its own.
        let given = isTurned ? PixelSize(image.height, image.width) : PixelSize(image.width, image.height)
        let shown = given.height < rows ? given : nil, labels = (0..<copies(given.height)).map { "[row\($0)]" }.joined()
        let pad = shown == nil ? "" : "split=\(copies(given.height))\(labels);\(labels)vstack=\(copies(given.height)),"
        // Four at a time are enough for one picture; several are converted side by side.
        let end = ["-c:v", "libsvtav1", "-preset", "6", "-svtav1-params", "avif=1:lp=4", "-f", "avif"]
        let tags = named.map { ":color_primaries=\($0.primaries):color_trc=\($0.transfer)" } ?? ""
        let colour = start + ["-vf", "\(turn)\(pad)scale=out_color_matrix=\(matrix):out_range=full,format=\(format),setparams=range=pc:colorspace=\(matrix == "bt2020" ? "bt2020nc" : matrix)\(tags)", "-crf", String(rate)] + end
        // Soft edges show every fault.
        let alpha = start + ["-vf", "\(turn)\(pad)alphaextract,scale=in_range=full:out_range=full,format=\(format),setparams=range=pc", "-crf", String(min(rate, 12))] + end
        return Parts(colour: colour, alpha: ImageConverter.hasAlpha(image) ? alpha : nil, profile: profile, details: ImageConverter.rawDetails(picture.metadata), size: picture.size, isTurned: isTurned, shown: shown,
                     // Measured: 28 bytes for each pixel, 47 for a deep one.
                     memory: image.width * image.height * (format == "yuv420p" ? 30 : 50))
    }

    // MARK: - The file

    /// Out of the two files ffmpeg wrote: one picture with its see-through part, its colours and its details.
    static func file(colour: Data, alpha: Data?, parts: Parts) throws -> Data {
        let colour = try picture(in: [UInt8](colour)), alpha = try alpha.map { try picture(in: [UInt8]($0)) }
        // Each with its number, its kind, its name, and what it holds.
        var items: [(kind: String, name: String, data: [UInt8])] = [("av01", "Color", colour.data)]
        // What the file says about the pictures, each by its place in this list: the see-through one has the size and depth of the other.
        var properties = [colour.size, colour.depth, colour.codec, colour.colours], own: [UInt8] = [1, 2, 0x83, 4], beside: [UInt8] = [1, 2], references: [UInt8] = []
        if let profile = parts.profile {
            properties.append(box("colr", Array("prof".utf8) + profile))
            own.append(UInt8(properties.count))
        }
        if let alpha {
            items.append(("av01", "Alpha", alpha.data))
            properties += [alpha.codec, box("auxC", [0, 0, 0, 0] + Array("urn:mpeg:mpegB:cicp:systems:auxiliary:alpha".utf8) + [0])]
            beside += [UInt8(0x80 | properties.count - 1), UInt8(properties.count)]
            references += box("auxl", bytes(2, 2) + bytes(1, 2) + bytes(1, 2))
        }
        // Both of which a reader has to follow, in this order.
        var changes: [[UInt8]] = []
        // What lies at the top, by its size and how far its middle is from the middle of the whole.
        if let shown = parts.shown { changes.append(box("clap", [shown.width, 1, shown.height, 1, 0, 1, shown.height * (1 - copies(shown.height)), 2].flatMap { bytes($0, 4) })) }
        // A quarter turn against the clock.
        if parts.isTurned { changes.append(box("irot", [1])) }
        for change in changes {
            properties.append(change)
            own.append(UInt8(0x80 | properties.count))
            beside.append(UInt8(0x80 | properties.count))
        }
        let associations = [own] + (alpha == nil ? [] : [beside])
        for (key, data) in parts.details {
            // Before the details of a camera: how far into them they begin.
            items.append(key == "exif" ? ("Exif", "Exif", [0, 0, 0, 0] + data) : ("mime", "XMP", [UInt8](data)))
            references += box("cdsc", bytes(items.count, 2) + bytes(1, 2) + bytes(1, 2))
        }

        let list = items.enumerated().map { number, item in
            box("infe", [2, 0, 0, 0] + bytes(number + 1, 2) + [0, 0] + Array(item.kind.utf8) + Array(item.name.utf8) + [0] + (item.kind == "mime" ? Array("application/rdf+xml".utf8) + [0] : []))
        }
        let fixed = colour.handler + box("pitm", [0, 0, 0, 0] + bytes(1, 2)), after = box("iinf", [0, 0, 0, 0] + bytes(items.count, 2) + list.flatMap { $0 })
            + (references.isEmpty ? [] : box("iref", [0, 0, 0, 0] + references))
            + box("iprp", box("ipco", properties.flatMap { $0 }) + box("ipma", [0, 0, 0, 0] + bytes(associations.count, 4) + associations.enumerated().flatMap { bytes($0 + 1, 2) + [UInt8($1.count)] + $1 }))
        // Where each one lies, counted from the start of the file: known only once the list itself has its length.
        var position = colour.kind.count + 12 + fixed.count + 16 + items.count * 14 + after.count + 8
        var places = [UInt8]()
        for (number, item) in items.enumerated() {
            places += bytes(number + 1, 2) + [0, 0] + bytes(1, 2) + bytes(position, 4) + bytes(item.data.count, 4)
            position += item.data.count
        }
        guard position <= Int(UInt32.max) else { throw ConversionFailure.encoder(message: OutputFormat.avif.name) }
        let meta = box("meta", [0, 0, 0, 0] + fixed + box("iloc", [0, 0, 0, 0, 0x44, 0] + bytes(items.count, 2) + places) + after)
        return Data(colour.kind + meta + box("mdat", items.flatMap(\.data)))
    }

    /// What ffmpeg's file holds: the picture as the encoder made it, and what the file says about it, box by box.
    private static func picture(in file: [UInt8]) throws -> (kind: [UInt8], handler: [UInt8], size: [UInt8], depth: [UInt8], codec: [UInt8], colours: [UInt8], data: [UInt8]) {
        let top = boxes(file, 0..<file.count)
        guard let kind = top["ftyp"], let meta = top["meta"] else { throw ConversionFailure.encoder(message: OutputFormat.avif.name) }
        let inside = boxes(file, (meta.lowerBound + 12)..<meta.upperBound)
        let kept = inside["iprp"].flatMap { boxes(file, ($0.lowerBound + 8)..<$0.upperBound)["ipco"] }.map { boxes(file, ($0.lowerBound + 8)..<$0.upperBound) } ?? [:]
        guard let handler = inside["hdlr"], let places = inside["iloc"], let size = kept["ispe"], let depth = kept["pixi"], let codec = kept["av1C"], let colours = kept["colr"] else {
            throw ConversionFailure.encoder(message: OutputFormat.avif.name)
        }
        // One picture in one piece, which is all ffmpeg writes for a single frame.
        let list = Array(file[places])
        guard list.count == 30, list[12...17] == [0x44, 0, 0, 1, 0, 1], list[20...21] == [0, 1] else { throw ConversionFailure.encoder(message: OutputFormat.avif.name) }
        let start = number(list[22..<26]), length = number(list[26..<30])
        guard length > 0, start + length <= file.count else { throw ConversionFailure.encoder(message: OutputFormat.avif.name) }
        return (Array(file[kind]), Array(file[handler]), Array(file[size]), Array(file[depth]), Array(file[codec]), Array(file[colours]), Array(file[start..<(start + length)]))
    }

    /// The boxes that follow each other in a stretch of the file, whole, by their names.
    private static func boxes(_ file: [UInt8], _ stretch: Range<Int>) -> [String: Range<Int>] {
        var found: [String: Range<Int>] = [:], position = stretch.lowerBound
        while position + 8 <= stretch.upperBound {
            let length = number(file[position..<(position + 4)])
            guard length >= 8, position + length <= stretch.upperBound else { break }
            found[String(decoding: file[(position + 4)..<(position + 8)], as: UTF8.self)] = position..<(position + length)
            position += length
        }
        return found
    }

    private static func number(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

    private static func bytes(_ number: Int, _ count: Int) -> [UInt8] { (0..<count).reversed().map { UInt8(number >> ($0 * 8) & 255) } }

    private static func box(_ name: String, _ content: [UInt8]) -> [UInt8] { bytes(content.count + 8, 4) + Array(name.utf8) + content }
}
