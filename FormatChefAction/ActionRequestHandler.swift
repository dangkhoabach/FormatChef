import AppKit

/// Finder's Quick Action. It can't convert anything itself: macOS gives it a closed room and little time. It hands the files to
/// the FormatChef it is a part of, which starts at once.
final class ActionRequestHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        // Used from the one task below only.
        nonisolated(unsafe) let providers = context.inputItems.compactMap { $0 as? NSExtensionItem }.flatMap { $0.attachments ?? [] }
        nonisolated(unsafe) let request = context
        Task {
            var files: [URL] = []
            for next in providers {
                nonisolated(unsafe) let provider = next
                if let file = await Self.file(of: provider) { files.append(file) }
            }
            await Self.hand(files)
            request.completeRequest(returningItems: [])
        }
    }

    /// Where the file is, not what is in it: for that macOS would make a copy first, of a film of any size.
    private static func file(of provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url?.isFileURL == true ? url : nil) }
        }
    }

    private static func hand(_ files: [URL]) async {
        // FormatChef.app/Contents/PlugIns/FormatChefAction.appex
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard !files.isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        guard let opened = try? await NSWorkspace.shared.open(files, withApplicationAt: app, configuration: configuration) else { return }
        // FormatChef looks at who sent the files (QuickAction.sent), so this process has to be there until it has.
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(500))
            if opened.isFinishedLaunching { return }
        }
    }
}
