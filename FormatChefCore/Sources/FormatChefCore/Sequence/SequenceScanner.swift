import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Finds the pictures of a sequence among what was chosen. Files are only ever read.
public enum SequenceScanner {
    /// The pictures as they lie in their folders, before any of them was opened.
    public struct Listing: Sendable {
        struct File: Hashable, Sendable {
            var url: URL
            /// Which of what was chosen it comes from, where that decides the order.
            var place = 0
            var bytes: Int64
            /// The raw file with the same name.
            var raw: URL?
            var rawBytes: Int64?
        }

        /// In the order of their names, as Finder has it: 2 before 10, and one folder after the other; or as they were chosen.
        var files: [File]
        public var source: URL
        public var name: String
        public var otherFiles: Int
        public var missing: PictureSequence.Names

        public var count: Int { files.count }
    }

    // MARK: - Which files there are

    /// Looks through folders, the ones in them too, and takes files as they are.
    /// `keepsOrder`: they follow each other as they were chosen, and only the pictures of one folder by their names.
    public static func list(_ chosen: [URL], keepsOrder: Bool = false) -> Listing {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .fileSizeKey]
        var pictures: [Listing.File] = [], others = 0, kinds: [String: Kind] = [:], seen: Set<URL> = []

        func take(_ url: URL, _ values: URLResourceValues?, _ place: Int) {
            guard values?.isRegularFile == true, seen.insert(url).inserted else { return }
            let fileExtension = url.pathExtension.lowercased()
            // Asked once: macOS takes its time to look up what an extension means.
            let kind = kinds[fileExtension] ?? Kind(fileExtension)
            kinds[fileExtension] = kind
            if kind == .other { others += 1 } else { pictures.append(.init(url: url, place: keepsOrder ? place : 0, bytes: Int64(values?.fileSize ?? 0))) }
        }
        for (place, url) in chosen.map(\.standardizedFileURL).enumerated() {
            let values = try? url.resourceValues(forKeys: keys)
            guard values?.isDirectory == true, values?.isPackage != true else { take(url, values, place); continue }
            let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let file = walk?.nextObject() as? URL { take(file, try? file.resourceValues(forKeys: keys), place) }
        }

        let paired = pair(pictures) { kinds[$0.pathExtension.lowercased()] == .raw }
        var ordered = paired.map { (file: $0, path: $0.url.path) }
        ordered.sort { one, other in
            guard one.file.place == other.file.place else { return one.file.place < other.file.place }
            return one.path.localizedStandardCompare(other.path) == .orderedAscending
        }
        let files = ordered.map(\.file)
        let isFolder = chosen.count == 1 && (try? chosen[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        let source = isFolder ? chosen[0].standardizedFileURL : files.first?.url ?? chosen.first ?? URL(fileURLWithPath: "/")
        let shared = isFolder ? "" : sharedName(files.map { stem($0.url) })
        return Listing(
            files: files, source: source, name: isFolder ? source.lastPathComponent : shared.isEmpty ? source.deletingLastPathComponent().lastPathComponent : shared,
            otherFiles: others, missing: missing(files.map(\.url))
        )
    }

    private enum Kind {
        case picture, raw, other

        init(_ fileExtension: String) {
            let type = UTType(filenameExtension: fileExtension)
            self = if type?.conforms(to: .rawImage) == true { .raw }
            else if ["avif", "webp", "heic", "jxl"].contains(fileExtension) { .picture }
            else if let type, type.conforms(to: .image), !type.conforms(to: .svg), !type.conforms(to: .pdf) { .picture }
            else { .other }
        }
    }

    /// Cameras can write a raw file beside each picture: the two are one, not two pictures after each other.
    private static func pair(_ files: [Listing.File], isRaw: (URL) -> Bool) -> [Listing.File] {
        let raws = Dictionary(files.filter { isRaw($0.url) }.map { ($0.url.deletingPathExtension().path.lowercased(), $0) }) { first, _ in first }
        guard !raws.isEmpty else { return files }
        var used: Set<URL> = []
        var pictures = files.filter { !isRaw($0.url) }
        for index in pictures.indices {
            guard let raw = raws[pictures[index].url.deletingPathExtension().path.lowercased()] else { continue }
            pictures[index].raw = raw.url
            pictures[index].rawBytes = raw.bytes
            used.insert(raw.url)
        }
        return pictures + files.filter { isRaw($0.url) && !used.contains($0.url) }
    }

    private static func stem(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// What the names begin with, without the number: "Beach" for Beach_001 and Beach_002. Empty when that is nothing.
    static func sharedName(_ names: [String]) -> String {
        guard let first = names.first else { return "" }
        let shared = names.dropFirst().reduce(first) { $0.commonPrefix(with: $1) }
        return names.count == 1 ? first : shared.trimmingCharacters(in: .decimalDigits.union(.whitespaces).union(CharacterSet(charactersIn: "_-.(#")))
    }

    // MARK: - Numbers that are missing

    /// The numbers left out in each folder whose names differ in one number only.
    static func missing(_ files: [URL]) -> PictureSequence.Names {
        var missing = PictureSequence.Names(), folders: [String] = [], names: [String: [String]] = [:]
        for file in files {
            let folder = file.deletingLastPathComponent().path
            if names[folder] == nil { folders.append(folder) }
            names[folder, default: []].append(stem(file))
        }
        for folder in folders { addMissing(from: names[folder] ?? [], to: &missing) }
        return missing
    }

    private static func addMissing(from names: [String], to missing: inout PictureSequence.Names) {
        let parts = names.map(NumberedName.init)
        guard let first = parts.first, parts.allSatisfy({ $0.words == first.words }) else { return }
        // The one number that counts up; a name may have others, such as "Take 2".
        let counting = first.numbers.indices.filter { position in parts.contains { $0.numbers[position] != first.numbers[position] } }
        guard counting.count == 1, !parts.allSatisfy({ $0.isTime(at: counting[0]) }) else { return }
        let texts = parts.map { $0.numbers[counting[0]] }, numbers = texts.compactMap(Int.init)
        guard numbers.count == texts.count else { return }
        let sorted = Set(numbers).sorted(), gaps = zip(sorted, sorted.dropFirst())
        // 10, 20, 30: every tenth, and nothing missing in between.
        let step = gaps.reduce(0) { Self.commonDivisor($0, $1.1 - $1.0) }
        // Next to nothing of the range is there: numbers given out at random, or a clock's, and no counting.
        guard step > 0, (sorted.last! - sorted[0]) / step <= sorted.count * 10 else { return }
        let width = Set(texts.map(\.count)).count == 1 || texts.contains { $0.hasPrefix("0") } ? texts.map(\.count).min() ?? 0 : 0
        for (from, to) in gaps where to - from > step {
            let count = (to - from) / step - 1
            for number in 1...min(count, PictureSequence.Names.shown) {
                let text = String(from + number * step)
                missing.add(String(repeating: "0", count: max(0, width - text.count)) + text)
            }
            missing.count += max(0, count - PictureSequence.Names.shown)
        }
    }

    private static func commonDivisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : commonDivisor(b, a % b) }

    /// A name taken apart into its numbers and what stands around them.
    private struct NumberedName {
        /// One more than there are numbers.
        var words = [""]
        var numbers: [String] = []

        init(_ name: String) {
            var isInNumber = false
            for character in name {
                if character.isASCII, character.isNumber {
                    if isInNumber { numbers[numbers.count - 1].append(character) } else { numbers.append(String(character)); words.append("") }
                    isInNumber = true
                } else {
                    words[words.count - 1].append(character)
                    isInNumber = false
                }
            }
        }

        /// Whether the number is a date or part of a time of day after one, as in "20261229_083005" or "2026-12-29 at 08.30.05":
        /// those jump from 59 to 00, and seconds nobody took a picture in are not missing.
        func isTime(at position: Int) -> Bool {
            let number = numbers[position]
            if [8, 14, 17].contains(number.count) { return Self.isDate(number.prefix(4), number.dropFirst(4).prefix(2), number.dropFirst(6).prefix(2)) }
            for start in 0..<position {
                let whole = numbers[start]
                let end: Int
                if whole.count == 8, Self.isDate(whole.prefix(4), whole.dropFirst(4).prefix(2), whole.suffix(2)) {
                    end = start + 1
                } else if start + 2 < position, Self.isDate(whole[...], numbers[start + 1][...], numbers[start + 2][...]) {
                    end = start + 3
                } else { continue }
                // Hours, minutes and seconds in one, thousandths after them; or each by itself.
                if position == end, [6, 9].contains(number.count) { return Self.isClock([number.prefix(2), number.dropFirst(2).prefix(2), number.dropFirst(4).prefix(2)]) }
                let pairs = numbers[end...].prefix(3).prefix { $0.count == 2 }
                return pairs.count >= 2 && pairs.indices.contains(position) && Self.isClock(pairs.map { $0[...] })
            }
            return false
        }

        private static func isDate(_ year: Substring, _ month: Substring, _ day: Substring) -> Bool {
            year.count == 4 && month.count == 2 && day.count == 2
                && (1970...2199).contains(Int(year) ?? 0) && (1...12).contains(Int(month) ?? 0) && (1...31).contains(Int(day) ?? 0)
        }

        private static func isClock(_ parts: [Substring]) -> Bool {
            zip(parts, [23, 59, 59]).allSatisfy { (Int($0) ?? 99) <= $1 }
        }
    }

    // MARK: - What the pictures say

    /// Opens each picture for its size and when it was taken. Nil when there is no picture among them that can be read.
    public static func read(_ listing: Listing) async throws -> (sequence: PictureSequence, list: SequenceList)? {
        let files = listing.files, chunk = 32
        var details = [Details?](repeating: nil, count: files.count)
        try await withThrowingTaskGroup(of: (Int, [Details?]).self) { group in
            var next = 0
            func addNext() {
                guard next < files.count else { return }
                let start = next, part = files[start..<min(start + chunk, files.count)]
                next += chunk
                group.addTask { (start, try part.map { try Task.checkCancellation(); return Details($0.url) }) }
            }
            for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount) { addNext() }
            for try await (start, part) in group {
                details.replaceSubrange(start..<(start + part.count), with: part)
                addNext()
            }
        }

        guard let firstReadable = details.firstIndex(where: { $0 != nil }) else { return nil }
        let folder = commonFolder(files.map(\.url))
        func path(_ url: URL) -> String { String(url.path.dropFirst(folder.path == "/" ? 1 : folder.path.count + 1)) }
        let list = SequenceList(folder: folder, entries: files.indices.map { SequenceList.Entry(path: path(files[$0].url), raw: files[$0].raw.map(path), taken: details[$0]?.taken) })

        func span(_ order: [Int]) -> PictureSequence.Span {
            let first = files[order[0]]
            // One that can't be read stops the conversion later, by name; until then the next one tells the size.
            let size = (details[order[0]] ?? details[firstReadable]!).size
            return .init(first: first.url.lastPathComponent, last: files[order.last!].url.lastPathComponent, size: size, rawSize: first.raw.flatMap { Details($0)?.size })
        }
        var shapes: [Int: Int] = [:], unreadable = PictureSequence.Names(), undated = 0
        for (file, detail) in zip(files, details) {
            guard let detail else { unreadable.add(file.url.lastPathComponent); continue }
            shapes[Int((Double(detail.size.width) / Double(detail.size.height) * 100).rounded()), default: 0] += 1
            if detail.taken == nil { undated += 1 }
        }
        let byDate = undated == 0 && unreadable.count == 0 ? details.indices.sorted { (details[$0]!.taken!, $0) < (details[$1]!.taken!, $1) } : nil
        return (PictureSequence(
            id: UUID(), source: listing.source, cover: files[firstReadable].url, name: listing.name, count: files.count,
            bytes: files.reduce(0) { $0 + $1.bytes }, rawBytes: files.reduce(0) { $0 + ($1.rawBytes ?? $1.bytes) },
            byName: span(Array(files.indices)), byDate: byDate.map(span), undated: undated, shapes: shapes, missing: listing.missing, unreadable: unreadable,
            rawCount: files.count { $0.raw != nil }, otherFiles: listing.otherFiles
        ), list)
    }

    private struct Details: Sendable {
        var size: PixelSize
        var taken: String?

        init?(_ file: URL) {
            let properties: [CFString: Any]? = autoreleasepool {
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                guard let source = CGImageSourceCreateWithURL(file as CFURL, options), CGImageSourceGetCount(source) > 0 else { return nil }
                return CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options) as? [CFString: Any]
            }
            guard let properties, let size = ImageConverter.size(properties) else { return nil }
            self.size = size
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            // Cameras whose clock was never set write zeros or spaces.
            guard let date = exif?[kCGImagePropertyExifDateTimeOriginal] as? String, let year = Int(date.prefix(4)), year > 0 else { return }
            let fraction = (exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            taken = date + "." + fraction
        }
    }

    private static func commonFolder(_ files: [URL]) -> URL {
        var shared = files[0].deletingLastPathComponent().pathComponents
        for file in files.dropFirst() {
            let folder = file.deletingLastPathComponent().pathComponents
            shared = zip(shared, folder).prefix { $0 == $1 }.map(\.0)
        }
        return URL(fileURLWithPath: NSString.path(withComponents: shared), isDirectory: true)
    }
}
