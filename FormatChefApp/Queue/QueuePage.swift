import FormatChefCore
import SwiftUI
import UniformTypeIdentifiers

/// The list of files, whole or in part, with the sum of it on top and the settings of the chosen ones beside it.
struct QueuePage: View {
    let section: SidebarSection
    @Bindable private var controller = QueueController.shared
    @State private var isTargeted = false
    @FocusState private var listIsFocused: Bool

    private var queue: ConversionQueue { controller.queue }

    var body: some View {
        Group {
            if queue.jobs.isEmpty {
                EmptyQueue(isTargeted: isTargeted)
            } else {
                HStack(spacing: 0) {
                    list
                    Rectangle().fill(Theme.line).frame(width: 1)
                    Inspector().frame(width: 272)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            controller.add(urls.filter(\.isFileURL))
            return true
        } isTargeted: { isTargeted = $0 && controller.dragged == nil }
        .overlay {
            if isTargeted, !queue.jobs.isEmpty {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.accentText, lineWidth: 3).padding(4).allowsHitTesting(false)
            }
        }
        .toolbar { toolbar }
    }

    // MARK: - List

    private var shown: [ConversionJob] { queue.jobs.filter(section.shows) }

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
            .contextMenu { menu(job) }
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

    @ViewBuilder
    private func menu(_ job: ConversionJob) -> some View {
        // The menu of a file outside the selection is about that file alone.
        let ids = controller.selection.contains(job.id) ? controller.selection : [job.id]
        let jobs = queue.jobs.filter { ids.contains($0.id) }
        if jobs.contains(where: \.canStart) { Button("Convert") { controller.start(ids) } }
        if jobs.contains(where: { $0.isActive || $0.state == .waiting }) { Button("Stop") { controller.cancel(ids) } }
        let again = jobs.filter { switch $0.state { case .done, .failed, .cancelled: true; default: false } }
        if !again.isEmpty { Button("Convert Again") { controller.retry(Set(again.map(\.id))) } }
        Divider()
        if case .done(let result) = job.state {
            Button("Open the New File") { NSWorkspace.shared.open(result.file) }
            Button("Show the New File in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.file]) }
        }
        Button("Show the Original in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(jobs.flatMap { $0.isJoined ? $0.options.joined.map(\.source) : [$0.source] })
        }
        if queue.canJoin(ids) {
            Divider()
            Button("Join into One File") { controller.join(ids) }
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

    // MARK: - Title bar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarGap()
        if !queue.jobs.isEmpty {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    PresetMenuItems(families: OutputFormat.Family.allCases) { controller.applyToAll($0) }
                } label: {
                    Image(systemName: "list.bullet.clipboard")
                }
                .menuIndicator(.hidden)
                .help("Choose a preset for all")
                .accessibilityLabel("Choose a preset for all")
                Button { controller.removeFinished() } label: { Image(systemName: "trash") }
                    .help("Take finished files off the list")
                    .accessibilityLabel("Take finished files off the list")
                    .disabled(!queue.jobs.contains { if case .done = $0.state { true } else { false } })
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { controller.chooseFiles() } label: {
                Label("Add files", systemImage: "plus").labelStyle(.titleAndIcon).padding(.horizontal, 6)
            }
            .help("Add files or folders")
        }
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
    let families: [OutputFormat.Family]
    var chosen: String?
    let pick: (Preset) -> Void

    var body: some View {
        let all = Preset.builtIn + PresetStore.shared.own
        ForEach(families, id: \.self) { family in
            Section(family.title) {
                ForEach(all.filter { $0.settings.format.family == family }) { preset in
                    Toggle(isOn: Binding(get: { chosen == preset.id }, set: { _ in pick(preset) })) {
                        Label { Text(verbatim: preset.title) } icon: { Image(systemName: preset.systemImage) }
                    }
                }
            }
        }
    }
}

extension OutputFormat.Family {
    var title: LocalizedStringKey {
        switch self {
        case .video: "Video"
        case .audio: "Sound"
        case .animation: "Moving pictures"
        case .image: "Pictures"
        }
    }

    /// What a file of the kind can be made into.
    static func possible(for kind: MediaKind) -> [Self] {
        switch kind { case .video: [.video, .audio, .animation]; case .audio: [.audio]; case .image: [.image] }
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
        let totals = queue.totals, ready = queue.startable.count
        VStack(alignment: .leading, spacing: 12) {
            if isCompact {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        headline(ready: ready)
                        difference(totals, isLine: true)
                    }
                    Spacer(minLength: 0)
                    buttons(ready: ready, isNarrow: true)
                }
            } else {
                // Beside each other where there is room, the figures above each other where there isn't.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            headline(ready: ready)
                            count
                        }
                        Spacer(minLength: 12)
                        difference(totals, isLine: false)
                        buttons(ready: ready, isNarrow: false)
                    }
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            headline(ready: ready)
                            count
                            difference(totals, isLine: true)
                        }
                        Spacer(minLength: 0)
                        buttons(ready: ready, isNarrow: true)
                    }
                }
            }
            if totals.count > 0 {
                SizeBars(before: totals.before, after: totals.after, written: written(totals), isFinal: allDone, height: isCompact ? 9 : 11)
            }
        }
        .padding(isCompact ? 14 : 16)
        .card()
    }

    @ViewBuilder
    private func buttons(ready: Int, isNarrow: Bool) -> some View {
        Group {
            if queue.isWorking {
                if !isCompact {
                    Button { queue.cancelAll() } label: {
                        if isNarrow { Image(systemName: "stop.fill") } else { Text("Stop") }
                    }
                    .sideButton()
                    .help("Stop")
                    .accessibilityLabel("Stop")
                }
                MainButton(queue.isPaused ? "Go on" : "Pause", systemImage: queue.isPaused ? "play.fill" : "pause.fill") { controller.togglePause() }
            } else if ready > 0 {
                MainButton(ready == 1 || isNarrow ? "Convert" : "Convert \(ready) files", systemImage: "play.fill") { controller.start() }
            }
        }
        .controlSize(.large)
        .fixedSize()
    }

    private var allDone: Bool { !queue.isWorking && queue.startable.isEmpty }

    @ViewBuilder
    private func headline(ready: Int) -> some View {
        let size: CGFloat = isCompact ? 24 : 28
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
                if queue.isPaused {
                    Text("Paused")
                } else if queue.isWorking {
                    if let seconds = queue.overall.secondsLeft { Text(verbatim: Words.duration(seconds)) } else { Text("Working") }
                } else if ready > 0 {
                    Text("Ready")
                } else if queue.jobs.contains(where: { $0.state == .reading }) {
                    Text("Reading")
                } else {
                    Text("Nothing left to do")
                }
            }
            .font(.system(size: size, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.text)
            if queue.isWorking, !queue.isPaused, queue.overall.secondsLeft != nil {
                Text("left").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.secondaryText)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private var count: some View {
        Group {
            if queue.isWorking {
                let batch = queue.batchCounts
                if let speed = queue.jobs.first(where: { $0.state == .running && $0.progress.speed != nil })?.progress.speed, speed >= 0.1 {
                    Text("\(batch.finished) of \(batch.all) files done · \(Words.number(speed))× playing speed")
                } else {
                    Text("\(batch.finished) of \(batch.all) files done")
                }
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
    private func difference(_ totals: (before: Int64, after: Int64, count: Int), isLine: Bool) -> some View {
        let saved = totals.before - totals.after
        // Under a hundredth it is the same size.
        if totals.count > 0, abs(saved) * 100 > totals.before {
            let amount = (allDone ? "" : "≈ ") + Words.size(abs(saved))
            VStack(alignment: isLine ? .leading : .trailing, spacing: 1) {
                Text(saved > 0 ? "\(amount) lighter" : "\(amount) heavier")
                    .font(.system(size: isLine ? 12.5 : 14, weight: isLine ? .regular : .semibold))
                    .foregroundStyle(isLine ? Theme.secondaryText : Theme.text)
                if !isLine, totals.count < queue.jobs.count {
                    Text("in \(totals.count) of \(queue.jobs.count) files").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        }
    }

    /// Of all the new files together, how much is on the disk.
    private func written(_ totals: (before: Int64, after: Int64, count: Int)) -> Double {
        guard totals.after > 0 else { return 0 }
        let bytes = queue.jobs.reduce(0.0) { sum, job in
            guard let expected = job.expectedBytes else { return sum }
            if case .done = job.state { return sum + Double(expected) }
            return sum + (job.isActive && job.progress.stage == .converting ? Double(expected) * job.progress.fraction : 0)
        }
        return bytes / Double(totals.after)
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
            MainButton("Choose files…", systemImage: "plus") { controller.chooseFiles() }.controlSize(.extraLarge)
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
                    PresetMenuItems(families: OutputFormat.Family.possible(for: kind), chosen: preset.id) { controller.setPreset($0, for: kind) }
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
        switch self { case .video: "Videos"; case .audio: "Sound"; case .image: "Pictures" }
    }

    var systemImage: String {
        switch self { case .video: "film"; case .audio: "music.note"; case .image: "photo" }
    }
}
