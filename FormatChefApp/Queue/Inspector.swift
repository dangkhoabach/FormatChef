import FormatChefCore
import SwiftUI
import UniformTypeIdentifiers

/// The settings of the chosen files. With several of a kind chosen, a change goes to all of them.
struct Inspector: View {
    private let controller = QueueController.shared
    private let settings = SettingsStore.shared
    @State private var isCutting = false
    @State private var isCropping = false
    @State private var isShowingLog = false
    @State private var isNaming = false
    @State private var newName = ""
    /// What the lower cards are there for.
    @State private var filled: Kind?

    private struct Kind: Equatable {
        var media: MediaKind
        var isSequence: Bool
        var isStill: Bool
    }

    private var jobs: [ConversionJob] { controller.chosen.edited }

    var body: some View {
        VStack(spacing: 0) {
            if let job = jobs.first, let info = job.info {
                let kind = Kind(media: info.kind, isSequence: job.isSequence, isStill: job.options.still != nil)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if jobs.count > 1 {
                            Text("Settings of \(jobs.count) files").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                        } else if info.kind != .subtitles, info.kind != .audio || hasCover(job, info), !job.isSequence {
                            JobPicture(job: job, size: CGSize(width: 240, height: 122))
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Preset").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
                            presetMenu(job, info)
                        }
                        if controller.chosen.canJoin {
                            Button { controller.join(controller.selection) } label: { Label("Join into one file", systemImage: "link").frame(maxWidth: .infinity) }
                                .sideButton()
                                .help("One after the other, in the order of the list. The settings are those of the first.")
                        }
                        if controller.chosen.canMakeFilm {
                            Button { controller.makeFilm(of: controller.selection) } label: { Label("Make one video", systemImage: "film").frame(maxWidth: .infinity) }
                                .sideButton()
                                .help("One picture after the other, in the order of their names.")
                        }
                        if controller.chosen.canMakeStillFilm {
                            Button { controller.makeStillFilms(of: controller.selection) } label: { Label("Make a video with the picture", systemImage: "film").frame(maxWidth: .infinity) }
                                .sideButton()
                                .help("The picture stands still while the sound plays. Several files of sound become several videos.")
                        } else if info.kind == .audio || job.options.still != nil, !job.isJoined {
                            StillMenu(jobs: jobs)
                        }
                        if jobs.count == 1, job.isJoined { JoinedFiles(job: job) }
                        if jobs.count == 1, let sequence = job.options.sequence { SequenceRows(job: job, sequence: sequence).id(job.id) }
                        if filled == kind {
                            SettingsRows(job: job, info: info, isSingle: jobs.count == 1, isCutting: $isCutting, isCropping: $isCropping, change: change).id(job.id)
                        }
                        if jobs.count == 1, let count = job.options.sequence?.pictures.count {
                            Button { controller.separatePictures(job.id) } label: { Text("Take apart into \(count) files").frame(maxWidth: .infinity) }.sideButton()
                        }
                        if !canChange {
                            Text("Being converted. Stop it to change something.").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .padding(16)
                    .disabled(!canChange)
                }
                // A moment after the upper ones: all of the cards at once would stop the window for longer than anybody should notice.
                .onChange(of: kind, initial: true) { DispatchQueue.main.async { filled = kind } }
                .onDisappear { filled = nil }
                .sheet(isPresented: $isCutting) { CutSheet(job: job, info: job.options.still == nil ? info : info.soundOnly).inAppLanguage() }
                .sheet(isPresented: $isCropping) { CropSheet(job: job, info: info).inAppLanguage() }
            } else {
                Text(controller.selection.isEmpty ? "Choose a file to see its settings" : "This file has no settings")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            footer
        }
        .background(Theme.sidebar)
        .alert("Save as a preset", isPresented: $isNaming) {
            TextField("Name", text: $newName)
            Button("Save") { save() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var canChange: Bool { controller.chosen.canChange }

    private func hasCover(_ job: ConversionJob, _ info: MediaInfo) -> Bool {
        switch job.options.cover { case .none?: false; case .replace: true; default: info.coverIndex != nil }
    }

    private func change(_ body: (inout ConversionSettings) -> Void) { controller.queue.change(Set(jobs.map(\.id)), body) }

    // MARK: - Preset

    private func presetMenu(_ job: ConversionJob, _ info: MediaInfo) -> some View {
        let preset = PresetStore.shared.preset(job.presetID)
        let isMixed = controller.chosen.haveDifferentSettings
        return Menu {
            PresetMenuItems(groups: PresetGroup.possible(for: info.kind), chosen: isMixed ? nil : preset?.id, isOffered: { !(job.isSequence || job.isJoined || job.options.still != nil || $0.settings.format.family == .subtitles) || job.takes($0.settings) }) { controller.queue.apply($0, to: Set(jobs.map(\.id))) }
            Divider()
            Button("Save as a Preset…") {
                newName = Words.summary(job.settings)
                isNaming = true
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: preset?.systemImage ?? "slider.horizontal.3").foregroundStyle(Theme.accentText).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Group {
                        if isMixed { Text("Different settings") } else if let preset { Text(verbatim: preset.title) } else { Text("Your own settings") }
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    if !isMixed { Text(verbatim: job.isSequence ? Words.summary(job.settings, isSequence: true) : preset?.summary ?? Words.summary(job.settings)).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.accentText))
            .contentShape(Rectangle())
            // One button to VoiceOver, not one for each thing in it.
            .accessibilityElement(children: .combine)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(Text(verbatim: isMixed ? "" : Words.summary(job.settings)))
        .accessibilityHint("Preset")
    }

    private func save() {
        guard let job = jobs.first, !newName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let preset = PresetStore.shared.add(name: newName.trimmingCharacters(in: .whitespaces), settings: job.settings)
        controller.queue.apply(preset, to: Set(jobs.map(\.id)))
    }

    // MARK: - Where to

    private var footer: some View {
        HStack(spacing: 8) {
            FolderMenu(isForPictures: jobs.first?.isSequence == true)
            Spacer(minLength: 0)
            Button { isShowingLog = true } label: {
                Image(systemName: "terminal").frame(width: 26, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .help("Command and log")
            .accessibilityLabel("Command and log")
            .disabled(logged == nil)
            .opacity(logged == nil ? 0.4 : 1)
            .sheet(isPresented: $isShowingLog) { if let logged { LogSheet(job: logged).inAppLanguage() } }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var logged: ConversionJob? { controller.chosen.logged }
}

/// Shows a picture while the sound plays, which makes a video of it, or only makes sound of it again.
private struct StillMenu: View {
    let jobs: [ConversionJob]
    private let controller = QueueController.shared

    var body: some View {
        let ids = Set(jobs.map(\.id)), isFilm = jobs.contains { $0.options.still != nil }
        Menu {
            if jobs.allSatisfy({ $0.info?.coverSize != nil }) { Button("Its Own Cover") { controller.showOwnCover(with: ids) } }
            Button("Choose a Picture…") { controller.chooseStill(for: ids) }
            if isFilm {
                Divider()
                Button("None, Only the Sound") { controller.showNothing(with: ids) }
            }
        } label: {
            Label(isFilm ? "Another picture" : "Make a video with a picture", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .sideButton()
        .wide()
        .help("The picture stands still while the sound plays.")
    }
}

extension MediaInfo {
    /// A film of one picture is cut by its sound: there is nothing else in it that moves.
    var soundOnly: MediaInfo {
        var info = self
        (info.kind, info.video) = (.audio, nil)
        return info
    }
}

/// Where new files go. Settings has the same choice.
struct FolderMenu: View {
    /// A film from pictures goes beside their folder.
    var isForPictures = false
    private let settings = SettingsStore.shared

    var body: some View {
        Menu {
            Toggle("Next to the original", isOn: Binding(get: { settings.settings.folder == nil }, set: { _ in use(nil) }))
            if let folder = settings.settings.folder {
                Toggle(isOn: .constant(true)) { Text(verbatim: (folder as NSString).lastPathComponent) }
            }
            Divider()
            Button("Choose a Folder…", action: choose)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder").foregroundStyle(Theme.secondaryText)
                if settings.settings.folder == nil {
                    if isForPictures { Text("Next to the pictures") } else { Text("Next to the original") }
                } else if let folder = settings.folder {
                    Text(verbatim: folder.lastPathComponent)
                } else {
                    // On a disk that was taken out.
                    Text("Folder not there: next to the original").foregroundStyle(Theme.warning)
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(Text(verbatim: settings.settings.folder ?? ""))
        .accessibilityHint("Where new files go")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        use(folder.path)
    }

    private func use(_ path: String?) {
        settings.settings.folder = path
        QueueController.shared.measureRoom()
    }
}

// MARK: - The rows

private struct SettingsRows: View {
    let job: ConversionJob
    let info: MediaInfo
    let isSingle: Bool
    @Binding var isCutting: Bool
    @Binding var isCropping: Bool
    let change: ((inout ConversionSettings) -> Void) -> Void
    private let queue = QueueController.shared.queue

    private var settings: ConversionSettings { job.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { cards }
    }

    @ViewBuilder
    private var cards: some View {
        if settings.takesFrames, let frames = settings.frames {
            FrameRows(job: job, info: info, frames: frames, isSingle: isSingle, change: change)
            SettingsCard("Files") {
                formatRow(FramesPlanner.formats)
                qualityRow
                if settings.format == .webp { note(Text("Pictures in WebP are slow to write.")) }
                FrameFiles(job: job, info: info, frames: frames, isSingle: isSingle, change: change)
            }
            SettingsCard {
                resizeRows(isFirst: true)
                turnRow
                cropRow
                cutRow
                argumentsRow
            }
        } else if job.isSequence, isSingle {
            SettingsCard {
                SmoothingRow(job: job)
                if settings.format.family == .video {
                    soundRows
                    if case .replace = job.options.audio {
                        if settings.video.codec != .proRes { bitRateRow("Sound quality") }
                        loudnessRow
                    }
                }
            }
            SettingsCard(settings.format.family == .video ? "Video" : "Moving pictures") { rows }
        } else {
            SettingsCard { rows }
        }
    }

    @ViewBuilder
    private var rows: some View {
        formatRow(OutputFormat.formats(settings.format.family))
        switch settings.format.family {
        case .subtitles: subtitleRows
        case .video: videoRows
        case .audio: audioRows
        case .animation: animationRows
        case .image: imageRows
        }
    }

    private func row(_ title: LocalizedStringKey, isFirst: Bool = false, @ViewBuilder control: () -> some View) -> some View {
        SettingRow(title, isFirst: isFirst, control: control)
    }

    private func note(_ text: Text) -> some View { SettingNote(text: text) }

    private func value<Value>(_ path: WritableKeyPath<ConversionSettings, Value>) -> Binding<Value> {
        Binding(get: { job.settings[keyPath: path] }, set: { new in change { $0[keyPath: path] = new } })
    }

    private func formatRow(_ formats: [OutputFormat]) -> some View {
        row("Format", isFirst: true) {
            Picker("Format", selection: Binding(get: { settings.format }, set: { new in change { $0.setFormat(new) } })) {
                ForEach(formats, id: \.self) { Text(verbatim: $0.name).tag($0) }
            }
        }
    }

    // MARK: Video

    @ViewBuilder
    private var videoRows: some View {
        let keeps = CommandPlanner.keepsVideo(info, settings: settings, options: job.options)
        row("Codec") {
            Picker("Codec", selection: value(\.video.codec)) {
                // Files put together are encoded: they hardly ever fit each other as they are.
                ForEach(settings.format.videoCodecs.filter { !(job.isJoined || job.isSequence || job.options.parts != nil) || $0 != .copy }, id: \.self) { Text(verbatim: Words.codec($0, keepsTransparency: settings.video.keepsTransparency == true)).tag($0) }
            }
        }
        if keeps, settings.video.codec != .copy, job.options.cut?.mode != .fast {
            note(Text("The picture already is what you ask for, so it is kept as it is."))
        }
        if settings.video.codec != .copy {
            if settings.video.codec != .proRes { rateRows }
            let isStill = job.options.still != nil
            // Of a film from pictures it stands with the shape of the frame, and how fast they follow each other has a place of its own.
            if !(job.isSequence && isSingle) {
                row("Size") { FilmSizes(settings: settings, info: info, choice: value(\.video.maxShortSide)) }
            }
            if !job.isSequence, !isStill {
                row("Frame rate") {
                    Picker("Frame rate", selection: value(\.video.maxFrameRate)) {
                        Text("Original").tag(Double?.none)
                        ForEach([60.0, 50, 30, 25, 24, 15], id: \.self) { Text("at most \(Words.number($0))").tag(Double?.some($0)) }
                    }
                }
            }
            if !isStill { turnRow }
            if info.video?.isHDR == true, settings.video.codec != .h264 {
                row("Keep HDR") { Toggle("Keep HDR", isOn: value(\.video.keepsHDR)).toggleStyle(.switch).controlSize(.mini) }
            }
            if settings.video.codec == .proRes || settings.video.codec == .vp9, !isStill, job.isSequence || info.video?.hasAlpha == true || settings.video.keepsTransparency == true {
                row("Keep transparency") {
                    Toggle("Keep transparency", isOn: Binding(get: { settings.video.keepsTransparency == true }, set: { new in change { $0.video.keepsTransparency = new ? true : nil } })).toggleStyle(.switch).controlSize(.mini)
                }
            }
            cropRow
            speedRow
        }
        cutRow
        if !job.isSequence {
            row("Keep video details") {
                Toggle("Keep video details", isOn: Binding(get: { settings.video.keepsDetails != false }, set: { new in change { $0.video.keepsDetails = new ? nil : false } })).toggleStyle(.switch).controlSize(.mini).help("Date, place, camera and title")
            }
            filmSoundRows
        }
        argumentsRow
    }

    private var turnRow: some View {
        row("Turn") {
            Picker("Turn", selection: value(\.video.rotation)) {
                Text("As it is").tag(0)
                Text("Right").tag(90)
                Text("Upside down").tag(180)
                Text("Left").tag(270)
            }
        }
    }

    @ViewBuilder
    private var filmSoundRows: some View {
        if job.options.cut?.mode == .fast, settings.video.codec != .copy {
            note(Text("A fast cut takes the picture as it is: size, crop, speed and turn don't change."))
        }
        soundRows
        if settings.video.codec != .copy, job.options.audio != .none {
            if settings.video.codec != .proRes { bitRateRow("Sound quality") }
            loudnessRow
        }
        if job.options.parts != nil, job.options.audio == .all, info.audio.count > 1 { note(Text("Parts that are put together keep one sound track: the first, or the one you choose.")) }
        if isSingle { SubtitleRows(job: job, row: { title, control in AnyView(row(title) { control }) }) }
    }

    private enum RateKind { case quality, bitRate, targetSize }

    private var rateKind: Binding<RateKind> {
        Binding {
            switch settings.video.rate { case .quality: .quality; case .bitRate: .bitRate; case .targetSize: .targetSize }
        } set: { kind in
            change {
                switch kind {
                case .quality: $0.video.rate = .quality(.standard)
                case .bitRate: $0.video.rate = .bitRate(4000)
                case .targetSize: $0.video.rate = .targetSize(25_000_000)
                }
            }
        }
    }

    @ViewBuilder
    private var rateRows: some View {
        row("Quality or size") {
            Picker("Quality or size", selection: rateKind) {
                Text("Quality").tag(RateKind.quality)
                Text("Bit rate").tag(RateKind.bitRate)
                // Pictures are encoded once: there is no film yet to try sizes on.
                if !job.isSequence, job.options.still == nil { Text("Under a size").tag(RateKind.targetSize) }
            }
        }
        switch settings.video.rate {
        case .quality(let quality):
            VStack(spacing: 4) {
                HStack {
                    Text("Quality").font(.system(size: 12.5)).foregroundStyle(Theme.text)
                    Spacer()
                    Text(quality.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                }
                let steps = VideoQuality.allCases
                Slider(value: Binding(
                    get: { Double(steps.firstIndex(of: quality) ?? 1) },
                    set: { new in change { $0.video.rate = .quality(steps[min(max(Int(new.rounded()), 0), steps.count - 1)]) } }
                ), in: 0...Double(steps.count - 1), step: 1) { Text("Quality") }
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityValue(Text(quality.title))
            }
            .padding(.bottom, 9)
        case .bitRate(let kilobits):
            row("Picture") {
                NumberField(value: kilobits, range: 100...200_000, unit: "kbps") { new in change { $0.video.rate = .bitRate(new) } }
            }
        case .targetSize(let bytes):
            row("Under") {
                NumberField(value: Int(bytes / 1_000_000), range: 1...100_000, unit: "MB") { new in change { $0.video.rate = .targetSize(Int64(new) * 1_000_000) } }
            }
            note(Text("Never larger than this. The picture gets smaller when it has to."))
        }
    }

    // MARK: Sound

    @ViewBuilder
    private var audioRows: some View {
        let isKept = CommandPlanner.keepsSound(info, settings: settings, options: job.options)
        if isKept || CommandPlanner.canKeepSound(info, settings: settings, options: job.options) {
            row("The sound as it is") {
                Toggle("The sound as it is", isOn: Binding(get: { isKept }, set: { new in change { $0.audio.keepsSound = new } })).toggleStyle(.switch).controlSize(.mini)
            }
            if isKept { note(Text("Nothing is encoded, so nothing gets worse, and it takes a moment.")) }
        }
        if !isKept {
            if !settings.format.isLossless { bitRateRow("Quality") }
            row("Channels") {
                Picker("Channels", selection: value(\.audio.channels)) {
                    Text("Original").tag(Int?.none)
                    Text("Stereo").tag(Int?.some(2))
                    Text("Mono").tag(Int?.some(1))
                }
            }
            if settings.format != .opus {
                row("Sample rate") {
                    Picker("Sample rate", selection: value(\.audio.sampleRate)) {
                        Text("Original").tag(Int?.none)
                        ForEach([48_000, 44_100, 22_050], id: \.self) { Text(verbatim: "\(Words.number(Double($0) / 1000)) kHz").tag(Int?.some($0)) }
                    }
                }
            }
        }
        if isSingle, info.audio.count > 1 { soundRows }
        coverRow
        loudnessRow
        speedRow
        cutRow
        argumentsRow
    }

    @ViewBuilder
    private var argumentsRow: some View {
        row("More for ffmpeg") { ArgumentsButton(text: settings.ffmpegArguments) { new in change { $0.ffmpegArguments = new } } }
        if let own = try? ExtraArguments(settings.ffmpegArguments), !own.videoFilters.isEmpty, settings.format.family == .audio || CommandPlanner.keepsVideo(info, settings: settings, options: job.options) {
            note(Text("The picture isn't encoded here, so filters for it do nothing."))
        }
    }

    /// Only songs have one, and only some formats hold it.
    @ViewBuilder
    private var coverRow: some View {
        if isSingle, info.kind == .audio, !job.isJoined, settings.format.holdsCover {
            row("Cover") {
                Menu {
                    if info.coverIndex != nil { Toggle("Its own", isOn: Binding(get: { job.options.cover == nil }, set: { _ in QueueController.shared.setCover(nil, for: job.id) })) }
                    Toggle("None", isOn: Binding(get: { job.options.cover == CoverChoice.none || job.options.cover == nil && info.coverIndex == nil }, set: { _ in QueueController.shared.setCover(CoverChoice.none, for: job.id) }))
                    if case .replace(let file) = job.options.cover { Toggle(isOn: .constant(true)) { Text(verbatim: file.lastPathComponent) } }
                    Divider()
                    Button("Choose a Picture…") { QueueController.shared.chooseCover(for: job.id) }
                } label: {
                    if case .replace(let file) = job.options.cover { Text(verbatim: file.lastPathComponent) } else if job.options.cover == nil, info.coverIndex != nil { Text("Its own") } else { Text("None") }
                }
            }
        }
    }

    // MARK: Subtitles

    @ViewBuilder
    private var subtitleRows: some View {
        let tracks = info.subtitles.enumerated().filter(\.element.isText)
        if isSingle, tracks.count > 1 {
            row("Subtitles") {
                Picker("Subtitles", selection: Binding(get: { job.options.subtitleTrack ?? tracks[0].element.index }, set: { new in queue.changeOptions(job.id) { $0.subtitleTrack = new } })) {
                    ForEach(tracks, id: \.element.index) { number, track in Text(verbatim: Words.track(track, number: number + 1)).tag(track.index) }
                }
            }
        }
        if info.kind != .subtitles { cutRow }
    }

    private var loudnessRow: some View {
        row("Loudness") {
            Picker("Loudness", selection: value(\.audio.loudness)) {
                Text("Original").tag(Double?.none)
                Text("Web, −14 LUFS").tag(Double?.some(-14))
                Text("Podcast, −16 LUFS").tag(Double?.some(-16))
                Text("Television, −23 LUFS").tag(Double?.some(-23))
            }
            .help("Brings quiet and loud files to the same loudness. The sound is listened to once first.")
        }
    }

    @ViewBuilder
    private var speedRow: some View {
        if !job.isSequence, job.options.still == nil { row("Speed") {
            Picker("Speed", selection: Binding(get: { settings.speed ?? 1 }, set: { new in change { $0.speed = new == 1 ? nil : new } })) {
                ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { speed in
                    if speed == 1 { Text("Original").tag(speed) } else { Text(verbatim: "\(Words.number(speed, digits: 2))×").tag(speed) }
                }
            }
            .help("Slower or faster. Voices keep their pitch.")
        } }
    }

    private func bitRateRow(_ title: LocalizedStringKey) -> some View {
        row(title) {
            Picker(title, selection: value(\.audio.bitRate)) {
                let steps = [320, 256, 192, 160, 128, 96, 64]
                ForEach(steps + (settings.audio.bitRate.map { steps.contains($0) ? [] : [$0] } ?? []), id: \.self) { Text(verbatim: "\($0) kbps").tag(Int?.some($0)) }
            }
        }
    }

    @ViewBuilder
    private var soundRows: some View {
        if isSingle {
            row("Sound") {
                Menu {
                    choice("All tracks", .all).disabled(info.audio.isEmpty)
                    if info.audio.count > 1 {
                        ForEach(Array(info.audio.enumerated()), id: \.element.id) { position, track in
                            Toggle(isOn: chosen(.track(track.index))) { Text(verbatim: Words.track(track, number: position + 1)) }
                        }
                    }
                    if settings.format.family == .video {
                        choice("None", .none)
                        Divider()
                        Button("Another File…", action: chooseSound)
                    }
                } label: { soundLabel }
            }
        }
    }

    @ViewBuilder
    private var soundLabel: some View {
        switch job.options.audio {
        case .all: if info.audio.isEmpty { Text("None") } else { Text("All tracks") }
        case .none: Text("None")
        case .track(let index): Text(verbatim: info.audio.firstIndex { $0.index == index }.map { Words.track(info.audio[$0], number: $0 + 1) } ?? "")
        case .replace(let file): Text(verbatim: file.lastPathComponent)
        }
    }

    private func chosen(_ audio: AudioChoice) -> Binding<Bool> {
        Binding(get: { job.options.audio == audio }, set: { _ in queue.changeOptions(job.id) { $0.audio = audio } })
    }

    private func choice(_ title: LocalizedStringKey, _ audio: AudioChoice) -> some View { Toggle(title, isOn: chosen(audio)) }

    private func chooseSound() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .audiovisualContent]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        queue.changeOptions(job.id) { $0.audio = .replace(file) }
    }

    // MARK: Moving pictures

    @ViewBuilder
    private var animationRows: some View {
        row("Size") {
            Picker("Size", selection: value(\.animation.maxLongSide)) {
                ForEach([1280, 960, 800, 640, 480, 320, 240], id: \.self) { Text(verbatim: "\($0) px").tag($0) }
            }
        }
        if !job.isSequence {
            row("Frame rate") {
                Picker("Frame rate", selection: value(\.animation.frameRate)) {
                    ForEach([30.0, 24, 20, 15, 12, 10, 8], id: \.self) { Text(verbatim: "\(Words.number($0)) fps").tag($0) }
                }
            }
        }
        cropRow
        speedRow
        cutRow
        argumentsRow
        if let duration = CommandPlanner.duration(info, settings: settings, options: job.options), duration > 30 {
            note(job.isSequence ? Text("More than half a minute makes a very large file.") : Text("More than half a minute makes a very large file. Cut out the part you need."))
        }
    }

    // MARK: Pictures

    private enum ResizeKind { case original, longSide, percent }

    @ViewBuilder
    private func resizeRows(isFirst: Bool = false) -> some View {
        row("Size", isFirst: isFirst) {
            Picker("Size", selection: Binding<ResizeKind> {
                switch settings.image.resize { case .original: .original; case .longSide: .longSide; case .percent: .percent }
            } set: { kind in
                change { $0.image.resize = switch kind { case .original: .original; case .longSide: .longSide(1920); case .percent: .percent(50) } }
            }) {
                Text("Original").tag(ResizeKind.original)
                Text("Longest side").tag(ResizeKind.longSide)
                Text("Percent").tag(ResizeKind.percent)
            }
        }
        switch settings.image.resize {
        case .original: EmptyView()
        case .longSide(let side):
            row("Longest side") { NumberField(value: side, range: 16...30_000, unit: "px") { new in change { $0.image.resize = .longSide(new) } } }
        case .percent(let percent):
            row("Percent") { NumberField(value: percent, range: 1...100, unit: "%") { new in change { $0.image.resize = .percent(new) } } }
        }
    }

    @ViewBuilder
    private var qualityRow: some View {
        if !settings.format.isLossless {
            VStack(spacing: 4) {
                row("Quality") { Text(verbatim: "\(settings.image.quality)").font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text) }
                Slider(value: Binding(get: { Double(settings.image.quality) }, set: { new in change { $0.image.quality = Int(new.rounded()) } }), in: 10...100) { Text("Quality") }
                    .labelsHidden()
                    .controlSize(.small)
            }
            .padding(.bottom, 9)
        }
    }

    private enum PictureRate { case quality, size }

    /// By how it looks, or by what it may weigh.
    @ViewBuilder
    private var weightRows: some View {
        let isLossless = settings.format.isLossless, title: LocalizedStringKey = isLossless ? "Size of the file" : "Quality or size"
        row(title) {
            Picker(title, selection: Binding<PictureRate>(get: { settings.image.maxBytes == nil ? .quality : .size }, set: { new in change { $0.image.maxBytes = new == .size ? 500_000 : nil } })) {
                Text(isLossless ? "Any" : "Quality").tag(PictureRate.quality)
                Text("Under a size").tag(PictureRate.size)
            }
        }
        if let bytes = settings.image.maxBytes {
            row("Under") {
                NumberField(value: Int(bytes / 1000), range: 10...100_000, unit: "KB") { new in change { $0.image.maxBytes = Int64(new) * 1000 } }
            }
            note(isLossless ? Text("Never larger than this: the picture gets as small as it has to.") : Text("Never larger than this, at the best quality that fits. The picture only gets smaller when it has to."))
        } else {
            qualityRow
        }
    }

    @ViewBuilder
    private var iconRows: some View {
        note(settings.format == .ico ? Text("Every size from 16 to 256 pixels in one file, none larger than the picture. What isn't square gets see-through edges.")
            : Text("Every size macOS asks for, from 16 to 1024 pixels, none larger than the picture. What isn't square gets see-through edges."))
        cropRow
    }

    @ViewBuilder
    private var imageRows: some View {
        if settings.format.isIcon { iconRows } else { pictureRows }
    }

    @ViewBuilder
    private var pictureRows: some View {
        resizeRows()
        let isKept = info.canGiveJPEGBack(settings, crop: job.options.crop)
        if isKept {
            row("The original JPEG") {
                Toggle("The original JPEG", isOn: Binding(get: { settings.image.lossless != false }, set: { new in change { $0.image.lossless = new ? nil : false } })).toggleStyle(.switch).controlSize(.mini)
            }
            if settings.image.lossless != false { note(Text("This JPEG XL was made from a JPEG. You get that file back, byte for byte.")) }
        }
        if settings.format == .jxl, settings.image.maxBytes == nil {
            row("Keep every pixel") {
                Toggle("Keep every pixel", isOn: Binding(get: { settings.image.lossless == true }, set: { new in change { $0.image.lossless = new ? true : nil } })).toggleStyle(.switch).controlSize(.mini)
            }
            if settings.image.lossless == true, ["JPG", "JPEG"].contains(info.formatName), settings.image.resize == .original, job.options.crop == nil {
                note(settings.image.keepsMetadata ? Text("The JPEG is packed as it is, and FormatChef can give the very same file back.") : Text("The picture is packed as it is. With its details taken out, the very same JPEG can't be had back."))
            }
        }
        if !(settings.format == .jxl && settings.image.lossless == true), !(isKept && settings.image.lossless != false) { weightRows }
        if settings.format == .pdf { note(Text("Each picture becomes a page, at the size it says it has or fitted to A4.")) }
        if settings.format == .jpeg, settings.image.maxBytes == nil, settings.image.resize == .original, ["JPG", "JPEG"].contains(info.formatName) {
            note(Text("This already is a JPEG. Encoding it again costs a little quality and can make it larger."))
        }
        cropRow
        if settings.format.holdsPhotoDetails {
            row("Keep photo details") {
                Toggle("Keep photo details", isOn: value(\.image.keepsMetadata)).toggleStyle(.switch).controlSize(.mini).help("Date, place and camera")
            }
        }
    }

    // MARK: Cut

    @ViewBuilder
    private var cutRow: some View {
        if isSingle, !job.isJoined, !job.isSequence, let duration = info.duration, duration > 0.2 {
            row("Cut") {
                Button { isCutting = true } label: {
                    if let cut = job.options.cut {
                        Text(verbatim: Words.range(cut)).monospacedDigit()
                    } else if let parts = job.options.parts, let kept = job.options.keptDuration {
                        Text("\(parts.count) parts, \(Timecode.text(kept, isRough: true))").monospacedDigit()
                    } else {
                        Text("Whole file")
                    }
                }
            }
        }
    }
}

private extension SettingsRows {
    @ViewBuilder
    var cropRow: some View {
        if isSingle, !job.isJoined, !job.isSequence, job.options.still == nil, let size = info.video?.size ?? info.imageSize {
            let isTurned = job.turn % 180 == 90
            row("Crop") {
                Button { isCropping = true } label: {
                    if let crop = job.options.crop?.size(in: size) {
                        // As it is in the window for it, and in the new file.
                        Text(verbatim: Words.size(isTurned ? PixelSize(crop.height, crop.width) : crop)).monospacedDigit()
                    } else { Text("Whole picture") }
                }
            }
        }
    }
}

/// What a joined file is put together from, in the order it plays.
private struct JoinedFiles: View {
    let job: ConversionJob
    private let controller = QueueController.shared

    var body: some View {
        let parts = job.options.joined
        VStack(alignment: .leading, spacing: 6) {
            Text("Joined from \(parts.count) files").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            VStack(spacing: 0) {
                ForEach(parts.indices, id: \.self) { number in
                    if number > 0 { Rectangle().fill(Theme.line).frame(height: 1) }
                    HStack(spacing: 8) {
                        Text(verbatim: "\(number + 1)").font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.accentText).frame(width: 14)
                        Text(verbatim: parts[number].source.lastPathComponent).font(.system(size: 12.5)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                            .help(Text(verbatim: parts[number].source.path))
                        Spacer(minLength: 4)
                        Text(verbatim: Timecode.text(parts[number].duration, isRough: true)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.secondaryText)
                        Button { controller.queue.movePartUp(number, of: job.id) } label: {
                            Image(systemName: "arrow.up").font(.system(size: 11, weight: .medium)).frame(width: 20, height: 22).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.secondaryText)
                        .opacity(number == 0 ? 0 : 1)
                        .disabled(number == 0)
                        .help("Play earlier")
                        .accessibilityLabel("Play earlier")
                        .accessibilityHidden(number == 0)
                    }
                    .frame(height: 34)
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                Button("Take Apart") { controller.separate(job.id) }.linkButton().font(.system(size: 12.5)).frame(height: 34)
            }
            .padding(.leading, 13)
            .padding(.trailing, 8)
            .card()
        }
    }
}

private struct SubtitleRows: View {
    let job: ConversionJob
    let row: (LocalizedStringKey, AnyView) -> AnyView
    private let queue = QueueController.shared.queue

    private var choice: SubtitleChoice? { job.options.subtitles }
    /// Drawing on the picture means encoding it.
    private var canBurn: Bool { job.settings.video.codec != .copy && job.options.cut?.mode != .fast }
    /// A track has the times of the whole film.
    private var canBeTrack: Bool { job.options.parts == nil }

    private var isBurned: Bool { if case .burned = choice?.mode { true } else { false } }

    var body: some View {
        row("Subtitles", AnyView(Menu {
            Toggle("None", isOn: Binding(get: { choice == nil }, set: { _ in queue.changeOptions(job.id) { $0.subtitles = nil } }))
            if let choice { Toggle(isOn: .constant(true)) { Text(verbatim: choice.file.lastPathComponent) } }
            Divider()
            Button("Choose a File…", action: choose)
        } label: {
            if let choice { Text(verbatim: choice.file.lastPathComponent) } else { Text("None") }
        }))
        if let choice {
            row("Shown as", AnyView(Picker("Shown as", selection: Binding(
                get: { isBurned },
                set: { burned in change { $0.mode = burned ? .burned(SubtitleStyle()) : .track } }
            )) {
                if canBeTrack || !isBurned { Text("A track to switch on").tag(false) }
                if canBurn { Text("Part of the picture").tag(true) }
            }))
            switch choice.mode {
            case .track:
                row("Language", AnyView(Picker("Language", selection: Binding(get: { choice.language }, set: { new in change { $0.language = new } })) {
                    Text("Not said").tag(String?.none)
                    ForEach(Self.languages, id: \.self) { code in
                        Text(verbatim: AppLocale.selected.locale.localizedString(forLanguageCode: code) ?? code).tag(String?.some(code))
                    }
                }))
            case .burned(let style):
                row("Font", AnyView(Picker("Font", selection: Binding(get: { style.fontName }, set: { new in restyle(style) { $0.fontName = new } })) {
                    ForEach(Self.fonts.contains(style.fontName) ? Self.fonts : Self.fonts + [style.fontName], id: \.self) { Text(verbatim: $0).tag($0) }
                }))
                row("Letter size", AnyView(Picker("Letter size", selection: Binding(get: { style.fontSize }, set: { new in restyle(style) { $0.fontSize = new } })) {
                    Text("Small").tag(14)
                    Text("Medium").tag(18)
                    Text("Large").tag(24)
                }))
                row("Position", AnyView(Picker("Position", selection: Binding(get: { style.position }, set: { new in restyle(style) { $0.position = new } })) {
                    Text("Bottom").tag(SubtitleStyle.Position.bottom)
                    Text("Top").tag(SubtitleStyle.Position.top)
                }))
            }
        }
    }

    private func change(_ body: (inout SubtitleChoice) -> Void) {
        queue.changeOptions(job.id) { if var subtitles = $0.subtitles { body(&subtitles); $0.subtitles = subtitles } }
    }

    private func restyle(_ style: SubtitleStyle, _ body: (inout SubtitleStyle) -> Void) {
        var style = style
        body(&style)
        change { $0.mode = .burned(style) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SubtitleFile.extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        queue.changeOptions(job.id) { $0.subtitles = SubtitleChoice(file: file, mode: canBeTrack ? .track : .burned(SubtitleStyle()), language: AppLocale.selected == .vi ? "vie" : nil) }
    }

    static let languages = ["vie", "eng", "jpn", "kor", "zho", "tha", "fra", "deu", "spa", "por", "ita", "rus"]
    /// Only fonts that are on this Mac and have the letters of Vietnamese.
    static let fonts: [String] = ["Helvetica Neue", "Arial", "Avenir Next", "Georgia", "Tahoma", "Times New Roman", "Verdana"].filter { name in
        guard let font = NSFont(name: name, size: 12) else { return false }
        return font.coveredCharacterSet.isSuperset(of: CharacterSet(charactersIn: "ệữặỗ"))
    }
}

/// Sizes that make a film smaller: nothing is ever enlarged.
struct FilmSizes: View {
    let settings: ConversionSettings
    let info: MediaInfo
    @Binding var choice: Int?

    var body: some View {
        Picker("Size", selection: $choice) {
            Text("Original").tag(Int?.none)
            ForEach(sizes, id: \.self) { side in
                if side == ConversionSettings.shortSideOf4K, info.pictureCount != nil { Text("At most 4K").tag(Int?.some(side)) } else { Text(verbatim: "\(side)p").tag(Int?.some(side)) }
            }
        }
    }

    private var sizes: [Int] {
        let own = info.video?.size.shortSide ?? .max
        return [2160, 1440, 1080, 720, 540, 480, 360].filter { $0 < own || $0 == settings.video.maxShortSide }
    }
}

// MARK: - What cards are made of

/// A card of settings, with a word above it where there are several.
struct SettingsCard<Content: View>: View {
    private let title: LocalizedStringKey?
    private let content: Content

    init(_ title: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondaryText).accessibilityAddTraits(.isHeader) }
            VStack(spacing: 0) { content }
                .padding(.horizontal, 13)
                .padding(.vertical, 2)
                .card()
        }
    }
}

/// A name and its control, with a line above it.
struct SettingRow<Control: View>: View {
    private let title: LocalizedStringKey
    private let isFirst: Bool
    private let control: Control

    init(_ title: LocalizedStringKey, isFirst: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.isFirst = isFirst
        self.control = control()
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isFirst { Rectangle().fill(Theme.line).frame(height: 1) }
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.text).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 4)
                control.labelsHidden().controlSize(.small)
            }
            .frame(minHeight: 34)
        }
        .accessibilityElement(children: .contain)
    }
}

struct SettingNote: View {
    let text: Text

    var body: some View {
        text.font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 9)
    }
}

/// A number or a time typed in, taken with every key: a click on Convert doesn't end the typing. What makes no sense is put right when the field is left.
struct LiveField: View {
    let value: Double
    let range: ClosedRange<Double>
    var width: CGFloat = 58
    var read: (String) -> Double? = { Double($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }
    let show: (Double) -> String
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .frame(width: width)
            .focused($isFocused)
            .onAppear { text = show(value) }
            .onChange(of: text) { _, new in
                guard isFocused, let number = read(new), range.contains(number), number != value else { return }
                commit(number)
            }
            .onChange(of: value) { _, new in if !isFocused { text = show(new) } }
            .onChange(of: isFocused) { _, isFocused in if !isFocused { text = show(value) } }
            .onSubmit { text = show(value) }
    }
}

extension VideoQuality {
    var title: LocalizedStringKey {
        switch self { case .low: "Low"; case .standard: "Good"; case .high: "High"; case .best: "Best" }
    }
}

/// A number typed in, taken when the field is left or Return is pressed.
struct NumberField: View {
    let value: Int
    let range: ClosedRange<Int>
    let unit: String
    let commit: (Int) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 66)
                .focused($isFocused)
                .onSubmit(take)
                .onChange(of: isFocused) { _, isFocused in if !isFocused { take() } }
            Text(verbatim: unit).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
        }
        .onAppear { text = String(value) }
        .onChange(of: value) { _, new in text = String(new) }
    }

    private func take() {
        guard let number = Int(text.filter(\.isNumber)) else { return text = String(value) }
        let fitted = min(max(number, range.lowerBound), range.upperBound)
        text = String(fitted)
        if fitted != value { commit(fitted) }
    }
}

extension View {
    /// Sheets don't get the window's language.
    func inAppLanguage() -> some View { environment(\.locale, AppLocale.selected.locale).themed() }
}

// MARK: - Arguments of one's own

/// What goes to ffmpeg beside what the rows above say, typed in a small window of its own.
private struct ArgumentsButton: View {
    let text: String?
    let change: (String?) -> Void
    @State private var isTyping = false

    var body: some View {
        Button { isTyping = true } label: {
            if let text { Text(verbatim: text).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.tail).frame(maxWidth: 110) } else { Text("Nothing") }
        }
        .help(Text(verbatim: text ?? ""))
        .popover(isPresented: $isTyping, arrowEdge: .leading) { ArgumentsEditor(text: text ?? "", change: change).inAppLanguage() }
    }
}

struct ArgumentsEditor: View {
    @State var text: String
    let change: (String?) -> Void
    @Environment(\.dismiss) private var dismiss

    private static let example = "-vf hue=s=0 -metadata title=\"2026\""

    private var problem: ExtraArguments.Problem? {
        do { _ = try ExtraArguments(text); return nil } catch { return error }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("More for ffmpeg").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.text)
            Text("Added to the command FormatChef makes. Filters come after its own.").font(.system(size: 12)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 12.5, design: .monospaced))
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 84)
                .background(Theme.well, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                .accessibilityLabel("More for ffmpeg")
            if let problem {
                Label { Text(verbatim: Words.problem(problem)) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.system(size: 12)).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("For example: \(Self.example)").font(.system(size: 11.5)).foregroundStyle(Theme.tertiaryText).textSelection(.enabled)
            }
            HStack {
                Button("Take out") { use("") }.sideButton().disabled(text.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).sideButton()
                MainButton("Use") { use(text) }.disabled(problem != nil).keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(Theme.window)
    }

    private func use(_ new: String) {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        change(new.isEmpty ? nil : new)
        dismiss()
    }
}

// MARK: - Command and log

private struct LogSheet: View {
    let job: ConversionJob
    @Environment(\.dismiss) private var dismiss

    private var text: String { (job.log.commands + [""] + job.log.lines).joined(separator: "\n") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Command and log").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.text)
                Text(verbatim: job.name).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.middle)
            }
            .padding(18)
            ScrollView {
                Text(verbatim: text).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.text).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .background(Theme.card)
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 640, height: 440)
        .background(Theme.window)
    }
}
