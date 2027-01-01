import AppKit

/// Files let go on the icon in the menu bar. The window of the icon asks its delegate about them.
@MainActor
final class StatusDrop: NSObject, NSWindowDelegate {
    private weak var button: NSStatusBarButton?
    private let take: ([URL]) -> Void

    init(button: NSStatusBarButton?, take: @escaping ([URL]) -> Void) {
        self.button = button
        self.take = take
        super.init()
        button?.window?.registerForDraggedTypes([.fileURL])
        button?.window?.delegate = self
    }

    private func files(_ sender: any NSDraggingInfo) -> [URL] {
        // One of the list's own, dragged out of it, holds its address for other apps too.
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    @objc func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !files(sender).isEmpty else { return [] }
        button?.highlight(true)
        return .copy
    }

    @objc func draggingExited(_ sender: (any NSDraggingInfo)?) { button?.highlight(false) }
    @objc func draggingEnded(_ sender: any NSDraggingInfo) { button?.highlight(false) }

    @objc func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = files(sender)
        button?.highlight(false)
        guard !files.isEmpty else { return false }
        take(files)
        return true
    }
}
