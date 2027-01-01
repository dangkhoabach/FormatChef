import FormatChefCore
import SwiftUI
import UniformTypeIdentifiers

/// The list of files, whole or in part, with the sum of it on top and the settings of the chosen ones beside it.
struct QueuePage: View {
    let section: SidebarSection
    @Bindable private var controller = QueueController.shared
    @State private var isTargeted = false
    @FocusState private var listIsFocused: Bool
    /// Room for the scroll bar of the settings where it is always in sight, as with a mouse: it would take it from the cards.
    @State private var scrollBar = Self.scrollBarWidth

    private static var scrollBarWidth: CGFloat { NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0 }

    private var queue: ConversionQueue { controller.queue }

    var body: some View {
        let isEmpty = queue.jobs.isEmpty
        ZStack {
            // There from the start, only unseen: building it when the first file comes would stop the window for a moment.
            HStack(spacing: 0) {
                list
                Rectangle().fill(Theme.line).frame(width: 1)
                Inspector().frame(width: 272 + scrollBar)
            }
            .opacity(isEmpty ? 0 : 1)
            .disabled(isEmpty)
            .accessibilityHidden(isEmpty)
            if isEmpty { EmptyQueue(isTargeted: isTargeted) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            controller.add(urls.filter(\.isFileURL))
            return true
        } isTargeted: { isTargeted = $0 && controller.dragged == nil }
        .sheet(item: $controller.confirming, onDismiss: controller.askNext) { LargeOutputConfirm(job: $0).inAppLanguage() }
        .alert("This picture can't be read", isPresented: Binding(get: { controller.cannotRead != nil }, set: { if !$0 { controller.cannotRead = nil } }), presenting: controller.cannotRead) { _ in Button("OK") {} } message: { Text(verbatim: $0) }
        .alert("A video needs at least two pictures", isPresented: $controller.lacksPictures) { Button("OK") {} } message: {
            Text("There is only one in what you chose. A RAW file beside a picture of the same name counts as one with it.")
        }
        .overlay {
            if isTargeted, !queue.jobs.isEmpty {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accentText, lineWidth: 3).padding(4).allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in scrollBar = Self.scrollBarWidth }
        .toolbar { toolbar }
    }

    // MARK: - List

    private var shown: [ConversionJob] {
        guard let files = section.files(queue.sum) else { return queue.jobs }
        return queue.jobs.filter { files.contains($0.id) }
    }

    private var list: some View {
        let shown = shown, ids = shown.map(\.id)
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 10, pinnedViews: .sectionHeaders) {
                    Section {
                        ForEach(shown) { job in row(job, among: ids) }
                    } header: {
                        // Stays in sight; its background hides what scrolls under it.
                        QueueSummary().padding(.top, 10).padding(.bottom, 2).background(Theme.window)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($listIsFocused)
            .onMoveCommand { direction in
                guard direction == .up || direction == .down else { return }
                if let id = controller.step(direction == .up ? -1 : 1, in: ids) { withAnimation(.snappy(duration: 0.2)) { scroll.scrollTo(id) } }
            }
            .onDeleteCommand { controller.remove(controller.selection.intersection(ids)) }
            .onCommand(#selector(NSResponder.selectAll(_:))) { controller.selection = Set(ids) }
        }
        .overlay {
            if shown.isEmpty { Text(nothingShown).foregroundStyle(Theme.secondaryText).allowsHitTesting(false) }
        }
        .frame(minWidth: 420)
    }

    private var nothingShown: LocalizedStringKey {
        switch section {
        case .working: "Nothing is being converted"
        case .finished: "Nothing is finished yet"
        default: "Nothing went wrong"
        }
    }

    private func row(_ job: ConversionJob, among ids: [UUID]) -> some View {
        let isSelected = controller.selection.contains(job.id)
        return JobCard(job: job, isSelected: isSelected)
            .onTapGesture {
                let keys = NSEvent.modifierFlags
                controller.click(job.id, in: ids, adding: keys.contains(.command), reaching: keys.contains(.shift))
                listIsFocused = true
            }
            .onDrag { dragItem(job) }
            .onDrop(of: [.listedJob], delegate: MoveDelegate(target: job, controller: controller))
            .contextMenu { JobMenu(job: job) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: job.name))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction { controller.click(job.id, in: ids) }
    }

    /// A finished file goes to other apps; the others only move within the list.
    private func dragItem(_ job: ConversionJob) -> NSItemProvider {
        controller.dragged = job
        if case .done(let result) = job.state { return NSItemProvider(contentsOf: result.file) ?? NSItemProvider() }
        let item = NSItemProvider()
        item.registerDataRepresentation(forTypeIdentifier: UTType.listedJob.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        return item
    }

    // MARK: - Title bar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarGap()
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                PresetMenuItems(groups: PresetGroup.allCases) { controller.applyToAll($0) }
            } label: {
                Image(systemName: "list.bullet.clipboard")
            }
            .menuIndicator(.hidden)
            .help("Choose a preset for all")
            .accessibilityLabel("Choose a preset for all")
            .disabled(queue.jobs.isEmpty)
            Button { controller.removeFinished() } label: { Image(systemName: "trash") }
                .help("Take finished files off the list")
                .accessibilityLabel("Take finished files off the list")
                .disabled(queue.sum.finished.isEmpty)
        }
        ToolbarItem(placement: .primaryAction) {
            Button { controller.chooseFiles() } label: {
                Label("Add files", systemImage: "plus").labelStyle(.titleAndIcon).padding(.horizontal, 6)
            }
            .help("Add files or folders")
        }
    }
}

/// What can be done with a file of the list, or with all chosen ones when it is one of them.
private struct JobMenu: View {
    let job: ConversionJob
    private let controller = QueueController.shared
    private var queue: ConversionQueue { controller.queue }

    @ViewBuilder
    var body: some View {
        // The menu of a file outside the selection is about that file alone.
        let ids = controller.selection.contains(job.id) ? controller.selection : [job.id]
        let jobs = queue.jobs.filter { ids.contains($0.id) }
        if jobs.contains(where: \.canStart) { Button("Convert") { controller.start(ids) } }
        if jobs.contains(where: { $0.isActive || $0.state == .waiting }) { Button("Stop") { controller.cancel(ids) } }
        let again = jobs.filter { switch $0.state { case .done, .failed, .cancelled: true; default: false } }
        if !again.isEmpty { Button("Convert Again") { controller.retry(Set(again.map(\.id))) } }
        Divider()
        if case .done(let result) = job.state, result.pictureCount != nil {
            Button("Open the Folder") { NSWorkspace.shared.open(result.file) }
            Button("Show the Folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.file]) }
        } else if case .done(let result) = job.state {
            Button("Open the New File") { NSWorkspace.shared.open(result.file) }
            Button("Show the New File in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.file]) }
        }
        Button("Show the Original in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(jobs.flatMap { $0.isJoined ? $0.options.joined.map(\.source) : [$0.source] })
        }
        if queue.canJoin(ids) {
            Divider()
            Button("Join into One File") { controller.join(ids) }
        } else if queue.canMakeFilm(of: ids) {
            Divider()
            Button("Make One Video") { controller.makeFilm(of: ids) }
        } else if queue.canMakeStillFilm(of: ids) {
            Divider()
            Button("Make a Video with the Picture") { controller.makeStillFilms(of: ids) }
        } else if job.isSequence, job.isEditable {
            Divider()
            Button("Take Apart") { controller.separatePictures(job.id) }
        } else if job.isJoined, job.isEditable {
            Divider()
            Button("Take Apart") { controller.separate(job.id) }
        }
        Divider()
        Button("Move to the Top") { queue.move(ids, before: queue.jobs.first { !ids.contains($0.id) }?.id) }
        Button("Move to the Bottom") { queue.move(ids, before: nil) }
        Divider()
        Button("Take Off the List") { controller.remove(ids) }
    }
}

/// Moves the dragged file to the place of the one it is let go on.
private struct MoveDelegate: DropDelegate {
    let target: ConversionJob
    let controller: QueueController

    func validateDrop(info: DropInfo) -> Bool { controller.dragged != nil }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func dropEntered(info: DropInfo) {
        guard let dragged = controller.dragged, dragged.id != target.id else { return }
        let jobs = controller.queue.jobs
        guard let from = jobs.firstIndex(where: { $0.id == dragged.id }), let to = jobs.firstIndex(where: { $0.id == target.id }) else { return }
        // Going down it takes the place after the one it is over.
        let next = to > from ? (to + 1 < jobs.count ? jobs[to + 1].id : nil) : target.id
        withAnimation(.snappy(duration: 0.2)) { controller.queue.move([dragged.id], before: next) }
    }

    func performDrop(info: DropInfo) -> Bool {
        controller.dragged = nil
        return true
    }
}

/// Presets to pick from in a menu, by what they make.
struct PresetMenuItems: View {
    let groups: [PresetGroup]
    var chosen: String?
    /// Leaves out those the file can't take; all of them otherwise.
    var isOffered: (Preset) -> Bool = { _ in true }
    let pick: (Preset) -> Void

    var body: some View {
        let all = (Preset.builtIn + PresetStore.shared.own).filter(isOffered)
        ForEach(groups, id: \.self) { group in
            Section(group.title) {
                ForEach(all.filter { PresetGroup($0) == group }) { preset in
                    Toggle(isOn: Binding(get: { chosen == preset.id }, set: { _ in pick(preset) })) {
                        Label { Text(verbatim: preset.title) } icon: { Image(systemName: preset.systemImage) }
                    }
                }
            }
        }
    }
}

/// Presets by what they make, as the menus and the page of them sort them.
enum PresetGroup: CaseIterable {
    case video, audio, animation, image
    /// Pictures out of a film.
    case frames
    case subtitles

    init(_ preset: Preset) {
        self = switch preset.settings.format.family {
        case .video: .video
        case .audio: .audio
        case .animation: .animation
        case .image: preset.settings.takesFrames ? .frames : .image
        case .subtitles: .subtitles
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .video: "Video"
        case .audio: "Sound"
        case .animation: "Moving pictures"
        case .image: "Pictures"
        case .frames: "Frames"
        case .subtitles: "Subtitles"
        }
    }

    /// What a file of the kind can be made into.
    static func possible(for kind: MediaKind) -> [Self] {
        switch kind { case .video: [.video, .audio, .animation, .frames, .subtitles]; case .audio: [.audio]; case .image: [.image]; case .subtitles: [.subtitles] }
    }
}

// MARK: - The sum

/// How long it still takes, how much lighter everything gets, and the one main button.
struct QueueSummary: View {
    /// In the menu bar panel: smaller, and only the main button.
    var isCompact = false
    private let controller = QueueController.shared
    private var queue: ConversionQueue { controller.queue }

    var body: some View {
        let sum = queue.sum
        VStack(alignment: .leading, spacing: 12) {
            if isCompact {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        headline(sum)
                        difference(sum, isLine: true)
                    }
                    Spacer(minLength: 0)
                    buttons(sum, isNarrow: true)
                }
            } else {
                // Beside each other where there is room, the figures above each other where there isn't.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            headline(sum)
                            count(sum)
                        }
                        Spacer(minLength: 12)
                        difference(sum, isLine: false)
                        buttons(sum, isNarrow: false)
                    }
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            headline(sum)
                            count(sum)
                            difference(sum, isLine: true)
                        }
                        Spacer(minLength: 0)
                        buttons(sum, isNarrow: true)
                    }
                }
            }
            if sum.measured > 0 {
                SizeBars(before: sum.before, after: sum.after, written: sum.written, isFinal: sum.allDone, height: isCompact ? 9 : 11)
            }
        }
        .padding(isCompact ? 14 : 16)
        .card()
    }

    @ViewBuilder
    private func buttons(_ sum: QueueSum, isNarrow: Bool) -> some View {
        Group {
            if sum.isWorking {
                if !isCompact {
                    Button { queue.cancelAll() } label: {
                        if isNarrow { Image(systemName: "stop.fill") } else { Text("Stop") }
                    }
                    .sideButton()
                    .help("Stop")
                    .accessibilityLabel("Stop")
                }
                MainButton(queue.isPaused ? "Go on" : "Pause", systemImage: queue.isPaused ? "play.fill" : "pause.fill") { controller.togglePause() }
            } else if sum.ready > 0 {
                MainButton(sum.ready == 1 || isNarrow ? "Convert" : "Convert \(sum.ready) files", systemImage: "play.fill") { controller.start() }
            } else if sum.lacksRoom {
                MainButton("Convert", systemImage: "play.fill") {}.disabled(true)
            }
        }
        .controlSize(.large)
        .fixedSize()
    }

    @ViewBuilder
    private func headline(_ sum: QueueSum) -> some View {
        let size: CGFloat = isCompact ? 24 : 28
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
                if queue.isPaused {
                    Text("Paused")
                } else if sum.isWorking {
                    if let seconds = sum.secondsLeft { Text(verbatim: Words.duration(seconds)) } else { Text("Working") }
                } else if sum.ready > 0 {
                    if isCompact { Text("Ready") } else { Text("\(sum.ready) files ready") }
                } else if sum.isReading {
                    Text("Reading")
                } else if sum.lacksRoom {
                    Text("Not enough room")
                } else {
                    Text("Nothing left to do")
                }
            }
            .font(.system(size: size, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.text)
            if sum.isWorking, !queue.isPaused, sum.secondsLeft != nil {
                Text("left").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondaryText)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func count(_ sum: QueueSum) -> some View {
        Group {
            if sum.isWorking {
                if let speed = sum.speed, speed >= 0.1 {
                    Text("\(sum.batchFinished) of \(sum.batch) files done · \(Words.number(speed))× playing speed")
                } else {
                    Text("\(sum.batchFinished) of \(sum.batch) files done")
                }
            } else if let sentence = Words.plan(sum), sum.ready == queue.jobs.count {
                Text(verbatim: sentence).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("\(queue.jobs.count) files in the list")
            }
        }
        .font(.system(size: 12.5))
        .monospacedDigit()
        .foregroundStyle(Theme.secondaryText)
        .lineLimit(1)
    }

    @ViewBuilder
    private func difference(_ sum: QueueSum, isLine: Bool) -> some View {
        let saved = sum.before - sum.after
        // Under a hundredth it is the same size.
        if sum.measured > 0, abs(saved) * 100 > sum.before {
            let amount = (sum.allDone ? "" : "≈ ") + Words.size(abs(saved))
            VStack(alignment: isLine ? .leading : .trailing, spacing: 1) {
                Text(saved > 0 ? "\(amount) lighter" : "\(amount) heavier")
                    .font(.system(size: isLine ? 12.5 : 14, weight: isLine ? .regular : .semibold))
                    .foregroundStyle(isLine ? Theme.secondaryText : Theme.text)
                if !isLine, sum.measured < queue.jobs.count {
                    Text("in \(sum.measured) of \(queue.jobs.count) files").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        }
    }
}

// MARK: - Nothing there yet

struct EmptyQueue: View {
    let isTargeted: Bool
    private let controller = QueueController.shared

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 9) {
                Capsule().fill(Theme.track).frame(width: 270, height: 17)
                Capsule().fill(Theme.accent).frame(width: 92, height: 17)
            }
            .accessibilityHidden(true)
            VStack(spacing: 5) {
                Text("Drop videos, sound or pictures here").font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.text)
                Text("Folders work too. The originals are never changed.").foregroundStyle(Theme.secondaryText)
            }
            VStack(spacing: 13) {
                MainButton("Choose files…", systemImage: "plus") { controller.chooseFiles() }.controlSize(.extraLarge)
                Button { controller.choosePictures() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "film").accessibilityHidden(true)
                        Text("New Video from Pictures…").fontWeight(.semibold)
                    }
                }
                .linkButton()
            }
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                Text("What they become, unless you choose otherwise").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { defaults }
                    VStack(spacing: 8) { defaults }
                }
            }
            .padding(.bottom, 26)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTargeted ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(isTargeted ? Theme.accentText : Theme.track, style: StrokeStyle(lineWidth: isTargeted ? 2.5 : 1.5, dash: [7, 6]))
        }
        .padding(16)
    }

    private var defaults: some View {
        ForEach([MediaKind.video, .audio, .image], id: \.self) { kind in
            let preset = controller.preset(for: kind)
            HStack(spacing: 8) {
                Image(systemName: kind.systemImage).foregroundStyle(Theme.accentText).accessibilityHidden(true)
                Text(kind.title).foregroundStyle(Theme.text).fixedSize()
                Menu {
                    PresetMenuItems(groups: PresetGroup.possible(for: kind), chosen: preset.id) { controller.setPreset($0, for: kind) }
                } label: {
                    Text(verbatim: preset.title)
                }
                .fixedSize()
                .accessibilityLabel(kind.title)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
        }
    }
}

extension MediaKind {
    var title: LocalizedStringKey {
        switch self { case .video: "Videos"; case .audio: "Sound"; case .image: "Pictures"; case .subtitles: "Subtitles" }
    }

    var systemImage: String {
        switch self { case .video: "film"; case .audio: "music.note"; case .image: "photo"; case .subtitles: "captions.bubble" }
    }
}
