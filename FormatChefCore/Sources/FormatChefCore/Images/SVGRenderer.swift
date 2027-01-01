import Foundation
import WebKit

/// Draws SVG files with WebKit, which knows all of SVG; macOS's own way of showing them leaves out filters and more.
/// The drawing is loaded as a picture: nothing in it can run, and it can't reach other files or the network. It is read in a process of its own.
@MainActor
final class SVGRenderer {
    static let shared = SVGRenderer()

    private var view: WKWebView?
    /// One after the other: there is one page.
    private var last: Task<Void, Never>?

    /// How large the drawing says it is. A drawing that only says its shape gets whole numbers from WebKit, 37 by 150 for one of 1 by 4:
    /// the shorter side is then counted from the shape itself.
    func size(of file: URL) async throws -> (width: Double, height: Double) {
        let size = try await run(
            """
            let width = picture.naturalWidth, height = picture.naturalHeight;
            const box = new DOMParser().parseFromString(atob(data), "image/svg+xml").documentElement.viewBox?.baseVal;
            if (box && box.width > 0 && box.height > 0) {
                const shape = box.width / box.height;
                if (width >= height && Math.abs(height - width / shape) <= 1) height = width / shape;
                else if (width < height && Math.abs(width - height * shape) <= 1) width = height * shape;
            }
            return [width, height];
            """, file, [:])
        guard let sides = (size as? [NSNumber])?.map(\.doubleValue), sides.count == 2, sides[0] > 0, sides[1] > 0 else { throw ConversionFailure.unreadable }
        return (sides[0], sides[1])
    }

    /// The drawing at that size, as a PNG.
    func png(of file: URL, size: PixelSize) async throws -> Data {
        let text = try await run(
            """
            const canvas = document.createElement("canvas");
            canvas.width = width; canvas.height = height;
            canvas.getContext("2d").drawImage(picture, 0, 0, width, height);
            return canvas.toDataURL("image/png").split(",")[1];
            """, file, ["width": size.width, "height": size.height])
        guard let text = text as? String, let data = Data(base64Encoded: text), !data.isEmpty else { throw ConversionFailure.unreadable }
        return data
    }

    private func run(_ script: String, _ file: URL, _ values: [String: Any]) async throws -> Any? {
        let before = last
        let (done, finish) = AsyncStream.makeStream(of: Void.self)
        last = Task { for await _ in done {} }
        defer { finish.finish() }
        await before?.value
        guard let data = Self.contents(of: file) else { throw ConversionFailure.unreadable }
        var values = values
        values["data"] = data.base64EncodedString()
        let load = "const picture = new Image(); picture.src = \"data:image/svg+xml;base64,\" + data; await picture.decode();\n"
        do {
            return try await page().callAsyncJavaScript(load + script, arguments: values, in: nil, contentWorld: .page)
        } catch {
            // The process that draws may have been ended, by macOS or by the drawing: the next one gets a new page.
            view = nil
            throw Task.isCancelled ? ConversionFailure.cancelled : .unreadable
        }
    }

    private func page() -> WKWebView {
        if let view { return view }
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        let new = WKWebView(frame: CGRect(x: 0, y: 0, width: 16, height: 16), configuration: settings)
        view = new
        return new
    }

    /// SVGZ is the same, packed by gzip.
    private static func contents(of file: URL) -> Data? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard data.starts(with: [0x1F, 0x8B]), data.count > 18 else { return data }
        // Foundation unpacks the bare stream; the plain header is ten bytes, and more follows it only when one of its marks is set.
        guard data[3] & 0b1_0110 == 0 else { return nil }
        var start = 10
        if data[3] & 0b1000 != 0 {
            guard let end = data[start...].firstIndex(of: 0) else { return nil }
            start = end + 1
        }
        return try? (data[start..<(data.count - 8)] as NSData).decompressed(using: .zlib) as Data
    }
}
