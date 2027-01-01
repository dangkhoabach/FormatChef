import AppKit
import FormatChefCore
import Observation

/// The small panel beside the pointer that asks what files from Finder should become. One click, and they are converted
/// like any others of the list; the window stays closed.
@MainActor
@Observable
final class QuickPicker: NSObject, NSWindowDelegate {
    static let shared = QuickPicker()

    enum Phase: Equatable {
        case reading
        /// What the files can become.
        case choosing(QuickOffer)
        /// None of them can become anything; why.
        case useless(ConversionFailure)
        case converting
    }

    private(set) var files: [URL] = []
    /// Of the files that can be read.
    private(set) var infos: [URL: MediaInfo] = [:]
    private(set) var phase = Phase.reading
    private(set) var jobs: [ConversionJob] = []

    @ObservationIgnored private let controller: QueueController
    @ObservationIgnored private let presets: PresetStore
    @ObservationIgnored private let tools: MediaTools
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var panel: MenuBarPanel?
    /// The corner the panel hangs from: it grows downwards.
    @ObservationIgnored private var corner = NSPoint.zero
    @ObservationIgnored private var visible = NSRect.zero

    init(controller: QueueController = .shared, presets: PresetStore = .shared, tools: MediaTools = AppPaths.tools) {
        self.controller = controller
        self.presets = presets
        self.tools = tools
    }

    // MARK: - Asking

    /// Asks beside the pointer, or under that place on the screen, such as the icon in the menu bar.
    func ask(_ dropped: [URL], under place: NSRect? = nil) {
        read(dropped)
        show(under: place)
    }

    func read(_ dropped: [URL]) {
        reading?.cancel()
        (files, infos, jobs, phase) = (dropped, [:], [], .reading)
        reading = Task {
            let found = await Task.detached { FileIntake.files(from: dropped).map(\.standardizedFileURL) }.value
            guard !Task.isCancelled else { return }
            files = found
            var failure = ConversionFailure.unreadable
            // A few at a time, as the list does it.
            await withTaskGroup(of: (URL, Result<MediaInfo, ConversionFailure>).self) { group in
                for (number, file) in found.enumerated() {
                    if number >= 6, let next = await group.next() { keep(next, &failure) }
                    group.addTask { [tools] in
                        do { return (file, .success(try await tools.inspect(file))) } catch { return (file, .failure(error as? ConversionFailure ?? .unreadable)) }
                    }
                }
                for await next in group { keep(next, &failure) }
            }
            guard !Task.isCancelled else { return }
            let offer = QuickOffer(found.compactMap { file in infos[file].map { (file, $0) } }, usual: controller.preset(for:), own: presets.own)
            phase = offer.usual.isEmpty ? .useless(failure) : .choosing(offer)
        }
    }

    private func keep(_ next: (URL, Result<MediaInfo, ConversionFailure>), _ failure: inout ConversionFailure) {
        guard !Task.isCancelled else { return }
        switch next.1 {
        case .success(let info): infos[next.0] = info
        case .failure(let reason): failure = reason
        }
    }

    // MARK: - The answer

    /// Each file with that preset, or with the usual one of its kind. One that can't be read goes along: the list says what is wrong with it.
    func choose(_ preset: Preset?) {
        guard case .choosing = phase else { return }
        follow(controller.convert(files, preset: preset, origin: .quickAction))
    }

    func choose(_ together: QuickOffer.Together) {
        guard case .choosing = phase else { return }
        switch together {
        case .film: follow(controller.film(from: files).map { [$0] } ?? [])
        case .still(let picture, let size, let sounds): follow(controller.convert(sounds, origin: .quickAction, still: StillPicture(file: picture, size: size)))
        }
    }

    private func follow(_ started: [ConversionJob]) {
        // Everything was being converted already.
        guard !started.isEmpty else { return close() }
        jobs = started
        phase = .converting
    }

    func stop() { controller.cancel(Set(jobs.map(\.id))) }

    /// In the window, where everything else can be chosen.
    func openWindow() {
        let files = files, isStarted = phase == .converting
        close()
        if !isStarted { controller.add(files) }
        WindowPresenter.show(.all)
    }

    /// The pictures out of a film are so many that somebody has to agree first.
    func lookAtPictures() {
        let waiting = jobs.filter { $0.needsConfirmation && $0.canStart }.map(\.id)
        close()
        WindowPresenter.show(.all)
        controller.ask(waiting)
    }

    func showInFinder() {
        let made = results.map(\.file)
        close()
        NSWorkspace.shared.activateFileViewerSelecting(made)
    }

    // MARK: - How far it is

    var results: [ConversionResult] { jobs.compactMap { if case .done(let result) = $0.state { result } else { nil } } }
    var failures: [ConversionFailure] {
        jobs.compactMap { switch $0.state { case .failed(let failure), .unusable(let failure): failure; default: nil } }
    }
    var hasEnded: Bool { jobs.allSatisfy(\.hasEnded) }
    var fraction: Double {
        guard !jobs.isEmpty else { return 0 }
        return jobs.reduce(0) { $0 + ($1.hasEnded ? 1 : $1.progress.fraction) } / Double(jobs.count)
    }

    // MARK: - The panel

    var isOpen: Bool { panel?.isVisible == true }

    /// Whether the panel itself is showing how these went.
    func isShowing(_ job: ConversionJob) -> Bool { isOpen && jobs.contains { $0 === job } }

    private func show(under place: NSRect?) {
        let pointer = place.map { NSPoint(x: $0.midX, y: $0.minY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(place.map { NSPoint(x: $0.midX, y: $0.midY) } ?? pointer, $0.frame, false) } ?? NSScreen.main
        visible = screen?.visibleFrame ?? NSRect(origin: pointer, size: NSSize(width: 800, height: 600))
        corner = place == nil ? NSPoint(x: pointer.x - 26, y: pointer.y + 22) : NSPoint(x: pointer.x - QuickPickerView.width / 2, y: pointer.y - 6)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(Self.frame(height: panel.frame.height, corner: corner, visible: visible), display: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func makePanel() -> MenuBarPanel {
        let panel = MenuBarPanel(size: CGSize(width: QuickPickerView.width, height: 220), rootView: QuickPickerView(picker: self))
        panel.delegate = self
        // Opened by Finder's Quick Action, the app hides what it has.
        panel.canHide = false
        panel.onClose = { [weak self] in self?.close() }
        return panel
    }

    /// The panel is as tall as what it shows.
    func fit(height: CGFloat) {
        guard let panel, height > 0, abs(panel.frame.height - height) > 0.5 else { return }
        panel.setFrame(Self.frame(height: height, corner: corner, visible: visible), display: true)
    }

    /// Hanging from that corner, and all of it on the screen.
    static func frame(height: CGFloat, corner: NSPoint, visible: NSRect) -> NSRect {
        let width = QuickPickerView.width, gap = 8.0
        let x = max(visible.minX + gap, min(corner.x, visible.maxX - width - gap))
        let top = min(visible.maxY - gap / 2, max(corner.y, visible.minY + gap + height))
        return NSRect(x: x, y: top - height, width: width, height: height)
    }

    /// What was started goes on.
    func close() {
        reading?.cancel()
        panel?.orderOut(nil)
        (files, infos, jobs, phase) = ([], [:], [], .reading)
    }

    /// Like a menu, it goes when something else is clicked.
    func windowDidResignKey(_ notification: Notification) { close() }
}
