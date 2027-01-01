import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FormatChefCore

/// What a file has beside its picture and sound gets into the new one, or the window says that it doesn't.
struct LeftOutTests {
    func leftOut(_ id: String, _ info: MediaInfo, _ options: FileOptions = FileOptions(), change: (inout ConversionSettings) -> Void = { _ in }) -> [LeftOut] {
        var settings = Preset.builtIn(id)!.settings
        change(&settings)
        return CommandPlanner.leftOut(info, settings: settings, options: options)
    }

    @Test func subtitlesThatCannotGoInAreCounted() {
        let film = MediaInfo.film(subtitles: [SubtitleStream(index: 2, codec: "subrip"), SubtitleStream(index: 3, codec: "hdmv_pgs_subtitle"), SubtitleStream(index: 4, codec: "dvd_subtitle")])
        #expect(leftOut("plays-everywhere", film) == [.subtitles(2, fitMKV: true)])
        #expect(leftOut("under-25-mb", film) == [.subtitles(2, fitMKV: false)])
        #expect(leftOut("plays-everywhere", film) { $0.setFormat(.mkv) }.isEmpty)
        #expect(leftOut("plays-everywhere", .film(subtitles: [SubtitleStream(codec: "ass")])).isEmpty)
        #expect(leftOut("mp3", film).isEmpty && leftOut("gif", film).isEmpty)
        // What is put together loses all of them.
        let parts = FileOptions(parts: [TimeRangeCut(start: 0, end: 2), TimeRangeCut(start: 5, end: 9)])
        #expect(leftOut("plays-everywhere", film, parts) == [.subtitles(3, fitMKV: false)])
        let source = URL(fileURLWithPath: "/a.mkv")
        #expect(leftOut("plays-everywhere", film, FileOptions(joined: [JoinedPart(source: source, info: film), JoinedPart(source: source, info: .film())])) == [.subtitles(3, fitMKV: false)])
    }

    @Test func aPictureThatHasToGetSmallerIsNamed() {
        let wide = MediaInfo.film("hevc", PixelSize(5120, 2880))
        #expect(leftOut("plays-everywhere", wide) == [.size(PixelSize(4096, 2304))])
        #expect(leftOut("plays-everywhere", wide) { $0.video.rotation = 90 } == [.size(PixelSize(2304, 4096))])
        #expect(leftOut("smaller", wide).isEmpty && leftOut("older-devices", wide).isEmpty && leftOut("under-25-mb", wide).isEmpty)
        // Kept as it is, or small enough once it is cut out.
        #expect(leftOut("plays-everywhere", .film("h264", PixelSize(5120, 2880))).isEmpty)
        #expect(leftOut("plays-everywhere", wide, FileOptions(crop: CropArea(x: 0, y: 0, width: 0.5, height: 0.5))).isEmpty)
    }

    @Test func pagesAndTheBrightPartsOfAPhotoAreNamed() {
        var scan = MediaInfo(kind: .image, formatName: "TIFF", imageSize: PixelSize(100, 100))
        scan.pageCount = 3
        #expect(leftOut("jpeg", scan) == [.pages(of: 3)] && leftOut("tiff", scan).isEmpty)
        var photo = MediaInfo(kind: .image, formatName: "JPEG", imageSize: PixelSize(100, 100))
        photo.gainMap = .gray
        #expect(["jpeg", "heic", "avif", "jpeg-xl-lossless"].allSatisfy { leftOut($0, photo).isEmpty })
        #expect(["png", "webp", "tiff", "jpeg-xl"].allSatisfy { leftOut($0, photo) == [.gainMap(fitsOthers: true)] })
        photo.gainMap = .color
        #expect(leftOut("jpeg", photo) == [.gainMap(fitsOthers: false)])
    }
}

@Suite(.serialized, .enabled(if: tools.arePresent, "run scripts/build-ffmpeg.sh first"))
struct NothingLostTests {
    func convert(_ source: URL, _ settings: ConversionSettings, _ options: FileOptions = FileOptions(), folder: Folder) async throws -> (result: ConversionResult, info: MediaInfo) {
        let request = ConversionRequest(source: source, info: try await tools.inspect(source), settings: settings, options: options)
        let result = try await Converter(request, tools: tools, temporaryFiles: folder.temporaryFiles).run()
        return (result, try await tools.inspect(result.file))
    }

    func run(_ arguments: [String]) async throws {
        let exit = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-y"] + arguments).run()
        try #require(exit.succeeded, "\(exit.errorLines.joined(separator: "\n"))")
    }

    /// Everything ffprobe knows about the file, in one piece of text.
    func everything(_ file: URL) async throws -> String {
        let lines = Lines()
        _ = try await ToolProcess(tools.ffprobe, arguments: ["-v", "error", "-show_format", "-show_streams", file.path]) { lines.append($0) }.run()
        return lines.all.joined(separator: "\n")
    }

    // MARK: Large frames

    @Test(arguments: [
        ("5120x2880", PixelSize(4096, 2304)), ("5120x1440", PixelSize(4096, 1152)), ("2880x5120", PixelSize(2304, 4096)), ("7680x4320", PixelSize(4096, 2304)), ("4096x2304", PixelSize(4096, 2304)),
    ])
    func framesLargerThanH264HasBecomeSmaller(size: String, expected: PixelSize) async throws {
        let folder = try Folder(), clip = folder.file("screen.mov")
        try await makeClip(clip, size: size, seconds: 0.3, video: ["-c:v", "hevc_videotoolbox", "-allow_sw", "1", "-b:v", "20M", "-pix_fmt", "yuv420p", "-tag:v", "hvc1"])
        let (result, info) = try await convert(clip, Preset.builtIn("plays-everywhere")!.settings, folder: folder)
        #expect(info.video?.codec == "h264" && info.video?.size == expected && result.size == expected)
        if size == "5120x2880" {
            let part = JoinedPart(source: clip, info: try await tools.inspect(clip))
            #expect(try await convert(clip, Preset.builtIn("plays-everywhere")!.settings, FileOptions(joined: [part, part]), folder: folder).info.video?.size == expected)
            #expect(try await convert(clip, Preset.builtIn("smaller")!.settings, folder: folder).info.video?.size == PixelSize(5120, 2880))
        }
    }

    // MARK: Day, place and camera

    /// Labels a clip the way an iPhone does. macOS reads these only where Apple puts them, so Apple writes them here and reads the results.
    func makeRecording(_ file: URL, from clip: URL) async throws {
        let session = try #require(AVAssetExportSession(asset: AVURLAsset(url: clip), presetName: AVAssetExportPresetPassthrough))
        let details: [(AVMetadataIdentifier, String)] = [
            (.quickTimeMetadataCreationDate, "2025-06-01T10:04:05+0700"), (.quickTimeMetadataLocationISO6709, "+21.0300+105.8500+010.000/"),
            (.quickTimeMetadataMake, "Apple"), (.quickTimeMetadataModel, "iPhone 15 Pro"),
        ]
        session.metadata = details.map { identifier, value in
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
        session.outputURL = file
        session.outputFileType = .mov
        await session.export()
        try #require(session.status == .completed)
    }

    func recording(_ file: URL) async throws -> (date: Date?, place: String?, make: String?, model: String?) {
        let asset = AVURLAsset(url: file), items = try await asset.load(.commonMetadata)
        func text(_ key: AVMetadataKey) async throws -> String? { try await items.first { $0.commonKey == key }?.load(.stringValue) }
        return (try await asset.load(.creationDate)?.load(.dateValue), try await text(.commonKeyLocation), try await text(.commonKeyMake), try await text(.commonKeyModel))
    }

    @Test func theDayAndPlaceOfARecordingStay() async throws {
        let folder = try Folder(), clip = folder.file("clip.mov"), phone = folder.file("IMG_1.mov")
        try await makeClip(clip, seconds: 1)
        try await makeRecording(phone, from: clip)
        let taken = Date(timeIntervalSince1970: 1_748_747_045)
        let source = try await tools.inspect(phone)
        #expect(source.recording == Recording(date: "2025-06-01T10:04:05+0700", place: "+21.0300+105.8500+010.000/", make: "Apple", model: "iPhone 15 Pro"))

        for id in ["plays-everywhere", "smaller", "under-10-mb", "container-only", "editing"] {
            let (result, _) = try await convert(phone, Preset.builtIn(id)!.settings, folder: folder)
            let new = try await recording(result.file)
            #expect(new.date == taken && new.place == "+21.0300+105.8500+010.000/", "\(id): \(new)")
            if result.file.pathExtension == "mov" { #expect(new.make == "Apple" && new.model == "iPhone 15 Pro") }
        }
        // By way of an MKV, which has other names for all of it, and back.
        var mkv = Preset.builtIn("container-only")!.settings
        mkv.setFormat(.mkv)
        let (between, info) = try await convert(phone, mkv, folder: folder)
        #expect(info.recording == source.recording)
        let back = try await recording(try await convert(between.file, Preset.builtIn("container-only")!.settings, folder: folder).result.file)
        #expect(back.date == taken && back.place == "+21.0300+105.8500+010.000/")
        // Of joined films, the first one's.
        let part = JoinedPart(source: phone, info: source)
        #expect(try await recording(try await convert(phone, Preset.builtIn("plays-everywhere")!.settings, FileOptions(joined: [part, part]), folder: folder).result.file).date == taken)
    }

    @Test func detailsAreLeftOutEverywhereWhenAskedFor() async throws {
        let folder = try Folder(), clip = folder.file("clip.mov"), phone = folder.file("IMG_1.mov")
        try await makeClip(clip, seconds: 1)
        try await makeRecording(phone, from: clip)
        #expect(try await everything(phone).contains("21.03"))
        for format in OutputFormat.formats(.video) {
            var settings = Preset.builtIn("plays-everywhere")!.settings
            settings.setFormat(format)
            settings.video.keepsDetails = false
            let text = try await everything(try await convert(phone, settings, folder: folder).result.file)
            #expect(["21.03", "iPhone", "2025-06-01", "creation_time"].allSatisfy { !text.contains($0) }, "\(format): \(text)")
        }
        // What is made for a web page tells nobody where it was filmed.
        let text = try await everything(try await convert(phone, Preset.builtIn("web")!.settings, folder: folder).result.file)
        #expect(!text.contains("21.03"))
    }

    @Test func theTitleOfAFilmStaysToo() async throws {
        let folder = try Folder(), clip = folder.file("clip.mkv")
        try await makeClip(clip, seconds: 1, extra: ["-metadata", "title=Chuyến đi"])
        let (result, _) = try await convert(clip, Preset.builtIn("plays-everywhere")!.settings, folder: folder)
        let title = try await AVURLAsset(url: result.file).load(.commonMetadata).first { $0.commonKey == .commonKeyTitle }
        #expect(try await title?.load(.stringValue) == "Chuyến đi")
    }

    // MARK: Subtitles

    /// One picture of text from a Blu-ray: 8 × 2 points in one colour, for a second.
    func makePictureSubtitles(_ file: URL) throws {
        func segment(_ type: UInt8, at second: Double, _ content: [UInt8]) -> [UInt8] {
            let time = UInt32(second * 90_000)
            return Array("PG".utf8) + (0..<4).map { UInt8(truncatingIfNeeded: time >> (24 - $0 * 8)) } + [0, 0, 0, 0, type, UInt8(content.count >> 8), UInt8(content.count & 255)] + content
        }
        let frame: [UInt8] = [2, 128, 1, 104, 16], window: [UInt8] = [1, 0, 0, 10, 0, 10, 0, 8, 0, 2], line: [UInt8] = [0, 0x88, 1, 0, 0]
        let shown = segment(0x16, at: 0.2, frame + [0, 0, 0x80, 0, 0, 1, 0, 0, 0, 0, 0, 10, 0, 10]) + segment(0x17, at: 0.2, window)
            + segment(0x14, at: 0.2, [0, 0, 1, 235, 128, 128, 255]) + segment(0x15, at: 0.2, [0, 0, 0, 0xC0, 0, 0, 14, 0, 8, 0, 2] + line + line) + segment(0x80, at: 0.2, [])
        let gone = segment(0x16, at: 1.2, frame + [0, 1, 0, 0, 0, 0]) + segment(0x17, at: 1.2, window) + segment(0x80, at: 1.2, [])
        try Data(shown + gone).write(to: file)
    }

    /// A film with two tracks of styled text, one track of pictures of text and a font.
    func makeSubtitledFilm(_ file: URL, in folder: Folder) async throws {
        let text = folder.file("a.srt"), pictures = folder.file("a.sup"), font = folder.file("a.ttf")
        try "1\n00:00:00,100 --> 00:00:01,900\nXin chào\n".write(to: text, atomically: true, encoding: .utf8)
        try makePictureSubtitles(pictures)
        try Data(repeating: 7, count: 30_000).write(to: font)
        let clip = folder.file("clip.mkv")
        try await makeClip(clip)
        try await run(["-i", clip.path, "-i", text.path, "-i", pictures.path, "-map", "0", "-map", "1", "-map", "1", "-map", "2", "-c", "copy", "-c:s:0", "ass", "-attach", font.path, "-metadata:s:t", "mimetype=font/ttf", file.path])
    }

    @Test func anMKVKeepsItsFontsAndEverySubtitle() async throws {
        let folder = try Folder(), film = folder.file("film.mkv")
        try await makeSubtitledFilm(film, in: folder)
        #expect(try await tools.inspect(film).subtitles.map(\.codec) == ["ass", "subrip", "hdmv_pgs_subtitle"])
        for id in ["plays-everywhere", "smaller", "container-only"] {
            var settings = Preset.builtIn(id)!.settings
            settings.setFormat(.mkv)
            let (result, info) = try await convert(film, settings, folder: folder)
            #expect(info.subtitles.map(\.codec) == ["ass", "subrip", "hdmv_pgs_subtitle"])
            let font = folder.file("out.ttf")
            try? FileManager.default.removeItem(at: font)
            _ = try await ToolProcess(tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-dump_attachment:t:0", font.path, "-i", result.file.path]).run()
            #expect(FileManager.default.contentsEqual(atPath: font.path, andPath: folder.file("a.ttf").path), "\(id)")
        }
    }

    @Test func textStaysInMP4AndUnderASize() async throws {
        let folder = try Folder(), film = folder.file("film.mkv")
        try await makeSubtitledFilm(film, in: folder)
        for id in ["plays-everywhere", "under-10-mb"] {
            let (_, info) = try await convert(film, Preset.builtIn(id)!.settings, folder: folder)
            #expect(info.subtitles.map(\.codec) == ["mov_text", "mov_text"], "\(id)")
        }
        // The size holds with them in it, and neither the font nor the pictures of text weigh it down.
        var small = ConversionSettings(format: .mkv, video: VideoSettings(codec: .h264, rate: .targetSize(60_000)), audio: AudioSettings(bitRate: 32))
        #expect(try await convert(film, small, folder: folder).result.bytes <= 60_000)
        small.setFormat(.mp4)
        #expect(try await convert(film, small, folder: folder).result.bytes <= 60_000)
    }

    // MARK: Pictures

    func picture(_ width: Int, _ height: Int, _ red: Double = 0.5) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: red, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    @Test func aTIFFKeepsAllItsPages() throws {
        let folder = try Folder(), scan = folder.file("scan.tiff"), new = folder.file("new.tiff"), small = folder.file("small.tiff"), jpeg = folder.file("a.jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(scan as CFURL, UTType.tiff.identifier as CFString, 3, nil))
        let pages = (0..<3).map { picture(200 + $0 * 20, 300, Double($0) / 2) }
        for page in pages { CGImageDestinationAddImage(destination, page, nil) }
        #expect(CGImageDestinationFinalize(destination))
        #expect(ImageConverter.inspect(scan)?.pageCount == 3)
        try ImageConverter.convert(scan, to: new, format: .tiff, settings: ImageSettings())
        try ImageConverter.convert(scan, to: small, format: .tiff, settings: ImageSettings(resize: .percent(50)))
        for (file, scale) in [(new, 1), (small, 2)] {
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            #expect(CGImageSourceGetCount(source) == 3)
            for page in 0..<3 {
                let image = try #require(CGImageSourceCreateImageAtIndex(source, page, nil)), new = try #require(image.dataProvider?.data as Data?)[0], old = try #require(pages[page].dataProvider?.data as Data?)[0]
                #expect(image.width == (200 + page * 20) / scale && abs(Int(new) - Int(old)) <= 1, "page \(page): \(new) instead of \(old)")
            }
        }
        #expect(try ImageConverter.convert(scan, to: jpeg, format: .jpeg, settings: ImageSettings()) == PixelSize(200, 300))
    }

    /// A photo whose top left quarter gets brighter, lying on its side or not.
    func makePhoto(_ file: URL, type: UTType, orientation: Int = 1) throws {
        var gain = Data(repeating: 0, count: 400 * 300)
        for row in 0..<150 { gain.replaceSubrange(row * 400..<row * 400 + 200, with: repeatElement(255, count: 200)) }
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, picture(800, 600), [kCGImagePropertyOrientation: orientation, kCGImagePropertyMakerAppleDictionary: ["33": 1.01, "48": 0.0]] as CFDictionary)
        CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, [
            kCGImageAuxiliaryDataInfoData: gain,
            kCGImageAuxiliaryDataInfoDataDescription: [kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8, kCGImagePropertyWidth: 400, kCGImagePropertyHeight: 300, kCGImagePropertyBytesPerRow: 400] as [CFString: Any],
        ] as [CFString: Any] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// The size of the map, and how bright it is in the middle of each quarter: top left, top right, bottom left, bottom right.
    func map(_ file: URL) throws -> (size: PixelSize, quarters: [Int])? {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [CFString: Any] else { return nil }
        let layout = try #require(info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any]), data = try #require(info[kCGImageAuxiliaryDataInfoData] as? Data)
        let width = try #require(layout[kCGImagePropertyWidth] as? Int), height = try #require(layout[kCGImagePropertyHeight] as? Int), row = try #require(layout[kCGImagePropertyBytesPerRow] as? Int)
        let notes = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        #expect(notes?["33"] != nil, "without it the map has no strength")
        func isBright(_ x: Int, _ y: Int) -> Int {
            let line = height * y / 4, column = width * x / 4
            return data[line * row + column] >= 200 ? 1 : 0
        }
        return (PixelSize(width, height), [isBright(1, 1), isBright(3, 1), isBright(1, 3), isBright(3, 3)])
    }

    @Test func aPhotoStaysAsBrightAsItWas() throws {
        let folder = try Folder(), flat = folder.file("flat.heic"), turned = folder.file("turned.heic")
        try makePhoto(flat, type: .heic)
        try makePhoto(turned, type: .heic, orientation: 6)
        #expect(ImageConverter.inspect(flat)?.gainMap == .gray)
        for format in GainMap.formats {
            let new = folder.file("new." + format.fileExtension)
            func converted(_ file: URL, _ settings: ImageSettings = ImageSettings(), crop: CropArea? = nil) throws -> (size: PixelSize, quarters: [Int])? {
                try ImageConverter.convert(file, to: new, format: format, settings: settings, crop: crop)
                #expect(ImageConverter.inspect(new)?.gainMap == .gray, "\(format)")
                return try map(new)
            }
            #expect(try #require(try converted(flat)) == (PixelSize(400, 300), [1, 0, 0, 0]), "\(format)")
            // Turned upright, what was on the left is on top.
            #expect(try #require(try converted(turned)) == (PixelSize(300, 400), [0, 1, 0, 0]), "\(format)")
            #expect(try #require(try converted(flat, ImageSettings(resize: .percent(50), keepsMetadata: false))) == (PixelSize(200, 150), [1, 0, 0, 0]), "\(format)")
            // The lower three quarters of its height: the bright part is the upper third of them.
            #expect(try #require(try converted(flat, crop: CropArea(x: 0, y: 0.25, width: 0.5, height: 0.5))).quarters == [1, 1, 0, 0], "\(format)")
        }
        try ImageConverter.convert(flat, to: folder.file("new.png"), format: .png, settings: ImageSettings())
        #expect(ImageConverter.inspect(folder.file("new.png"))?.gainMap == nil)
    }
}
