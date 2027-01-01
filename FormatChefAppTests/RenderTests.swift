import AppKit
@testable import FormatChefCore
import SwiftUI
import Testing
@testable import FormatChef

/// Draws every page, the cut window and the menu bar panel to PNG files, light in English and dark in Vietnamese, from clips
/// the bundled ffmpeg draws for the purpose. Runs only from `scripts/render-pages.sh`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["FORMATCHEF_RENDER_DIR"] != nil))
struct RenderTests {
    private let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FORMATCHEF_RENDER_DIR"] ?? "/")
    private let small = NSSize(width: 920, height: 560), large = NSSize(width: 1200, height: 760)

    private func draw(_ name: String, _ view: some View, _ size: NSSize) async throws {
        for (language, appearance) in [("en", NSAppearance.Name.aqua), ("vi", .darkAqua)] {
            UserDefaults.standard.set(language, forKey: "languagePreference")
            let host = NSHostingView(rootView: view.environment(\.locale, Locale(identifier: language)).frame(width: size.width, height: size.height))
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            // Not a nested run loop: the tasks of the views run too.
            try await Task.sleep(for: .milliseconds(name.hasPrefix("cut") || name.hasPrefix("crop") ? 1500 : 600))
            let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            try #require(picture.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name)-\(language).png"))
            window.contentView = nil
        }
    }

    private func page(_ section: SidebarSection, _ name: String, _ size: NSSize) async throws {
        AppNavigationState.shared.sidebarSelection = section
        try await draw(name, ContentView(), size)
    }

    private func until(_ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(120)
        while !condition() {
            try #require(Date() < end)
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func clip(_ file: URL, _ arguments: String) async throws {
        let exit = try await ToolProcess(AppPaths.tools.ffmpeg, arguments: ["-nostdin", "-v", "error", "-y"] + arguments.split(separator: " ").map(String.init) + [file.path]).run()
        try #require(exit.succeeded, "\(exit.errorLines)")
    }

    @Test func renderPages() async throws {
        let languageBefore = UserDefaults.standard.string(forKey: "languagePreference")
        defer { UserDefaults.standard.set(languageBefore, forKey: "languagePreference") }
        let folder = try Folder()
        let sky = { (colors: String, size: String, rate: Int, seconds: Int) in
            "-f lavfi -i gradients=s=\(size):r=\(rate):d=\(seconds):\(colors):speed=0.02,noise=alls=3:allf=t -f lavfi -i sine=440:d=\(seconds)"
        }
        try await clip(folder.file("Beach trip with everyone, the second day at the sea.mov"), sky("c0=0x8fd3f4:c1=0x2b6f8a:nb_colors=2", "1920x1080", 30, 70) + " -c:v hevc_videotoolbox -b:v 12M -tag:v hvc1 -c:a aac_at")
        try await clip(folder.file("Wedding, final cut.mkv"), sky("c0=0xf9c9a7:c1=0x7a4a63:nb_colors=2", "1280x720", 25, 40) + " -c:v h264_videotoolbox -b:v 9M -c:a aac_at")
        try await clip(folder.file("Forest walk.avi"), sky("c0=0xd8e8b8:c1=0x47693b:nb_colors=2", "1280x720", 25, 20) + " -c:v mpeg4 -q:v 4 -c:a pcm_s16le")
        try await clip(folder.file("Interview.wav"), "-f lavfi -i anoisesrc=d=90:a=0.2 -ac 2 -ar 48000")
        try await clip(folder.file("Cover.png"), "-f lavfi -i gradients=s=2400x1600:c0=0xf6e7a8:c1=0x414a86:nb_colors=2 -frames:v 1")
        try folder.write("Notes.docx", "not a film")

        let controller = QueueController.shared, queue = controller.queue
        try await page(.all, "empty", large)
        try await page(.own, "own-empty", small)
        PresetStore.shared.add(name: "Gửi mẹ xem trên TV", settings: Preset.builtIn("older-devices")!.settings)
        controller.setPreset(PresetStore.shared.add(name: "For the shop window", settings: Preset.builtIn("web")!.settings), for: .video)
        try await page(.own, "own", small)
        controller.setPreset(Preset.builtIn("plays-everywhere")!, for: .video)
        try await page(.builtIn, "presets", large)
        try await page(.builtIn, "presets-small", small)
        try await page(.settings, "settings", NSSize(width: 920, height: 1250))

        controller.add([folder.url])
        controller.add([folder.file("Notes.docx")])
        try await until { queue.jobs.count == 6 && !queue.jobs.contains { $0.state == .reading } }
        let job = { (name: String) in queue.jobs.first { $0.source.lastPathComponent.hasPrefix(name) }! }
        queue.apply(Preset.builtIn("smaller")!, to: [job("Beach").id])
        try await until { queue.jobs.filter { $0.info?.kind == .video }.allSatisfy { $0.estimate != nil } }
        controller.selection = [job("Beach").id]
        try await page(.all, "ready", large)
        try await page(.all, "ready-small", small)

        func inspector(_ name: String, _ id: UUID, height: CGFloat = 760) async throws {
            controller.selection = [id]
            try await draw("settings-of-\(name)", Inspector().themed(), NSSize(width: 272, height: height))
        }
        queue.apply(Preset.builtIn("under-25-mb")!, to: [job("Wedding").id])
        queue.changeOptions(job("Wedding").id) {
            $0.subtitles = SubtitleChoice(file: folder.file("Wedding, final cut, Vietnamese.srt"), mode: .burned(SubtitleStyle()))
            $0.cut = TimeRangeCut(start: 3, end: 31.5)
        }
        try await inspector("video", job("Wedding").id, height: 980)
        queue.changeOptions(job("Wedding").id) { $0 = FileOptions() }
        try await inspector("sound", job("Interview").id)
        try await inspector("picture", job("Cover").id)
        queue.apply(Preset.builtIn("gif")!, to: [job("Forest").id])
        try await inspector("gif", job("Forest").id)
        queue.apply(Preset.builtIn("mp3")!, to: [job("Forest").id])
        controller.selection = Set(queue.jobs.prefix(3).map(\.id))
        let film = job("Beach")
        try await draw("cut", CutSheet(job: film, info: film.info!).themed(), NSSize(width: 760, height: 508))
        queue.changeOptions(film.id) { $0.cut = TimeRangeCut(start: 12.5, end: 48, mode: .fast) }
        try await draw("cut-fast", CutSheet(job: film, info: film.info!).themed(), NSSize(width: 760, height: 508))
        queue.changeOptions(film.id) { $0.cut = nil }

        try await draw("panel-idle", MenuBarPanelView(), NSSize(width: 360, height: 420))
        queue.apply(Preset.builtIn("smallest")!, to: [film.id, job("Wedding").id])
        controller.start()
        controller.selection = [film.id]
        try await until { film.progress.secondsLeft != nil && film.progress.expectedBytes != nil }
        try await page(.all, "working", large)
        try await page(.all, "working-small", small)
        try await draw("panel", MenuBarPanelView(), NSSize(width: 360, height: 460))
        controller.togglePause()
        try await page(.working, "paused", small)
        try await page(.failed, "failed", small)
        controller.cancel(Set(queue.jobs.map(\.id)))
        try await until { !queue.isWorking }
        try await page(.finished, "finished", small)
        await queue.shutDown()
        controller.remove(Set(queue.jobs.map(\.id)))
        try await draw("panel-empty", MenuBarPanelView(), NSSize(width: 360, height: 240))
    }

    /// Joining, cropping and the watched folders.
    @Test func renderEditing() async throws {
        let languageBefore = UserDefaults.standard.string(forKey: "languagePreference")
        defer { UserDefaults.standard.set(languageBefore, forKey: "languagePreference") }
        let folder = try Folder()
        let film = { (colors: String, size: String, seconds: Int) in
            "-f lavfi -i gradients=s=\(size):r=30:d=\(seconds):\(colors):nb_colors=2:speed=0.02 -f lavfi -i sine=440:d=\(seconds) -c:v h264_videotoolbox -b:v 6M -c:a aac_at"
        }
        try await clip(folder.file("Beach, morning.mov"), film("c0=0x8fd3f4:c1=0x2b6f8a", "1920x1080", 14))
        try await clip(folder.file("Beach, noon, everyone in the water.mov"), film("c0=0xf9c9a7:c1=0x7a4a63", "1920x1080", 9))
        try await clip(folder.file("From the phone.mov"), film("c0=0xd8e8b8:c1=0x47693b", "1080x1920", 11))
        try await clip(folder.file("Interview.wav"), "-f lavfi -i anoisesrc=d=60:a=0.2 -ac 2 -ar 48000")
        try await clip(folder.file("Photo.png"), "-f lavfi -i gradients=s=2400x1600:c0=0xf6e7a8:c1=0x414a86:nb_colors=2 -frames:v 1")

        let store = WatchedFolders.shared
        try await page(.folders, "folders-empty", small)
        for name in ["Screen recordings", "Camera"] {
            try FileManager.default.createDirectory(at: folder.file(name), withIntermediateDirectories: true)
            try store.add(folder.file(name))
        }
        store.setPreset("smaller", of: store.folders[0].id)
        try store.setOutput(folder.url, of: store.folders[1].id)
        let own = PresetStore.shared.add(name: "Gone", settings: Preset.builtIn("web")!.settings)
        store.setPreset(own.id, of: store.folders[1].id)
        PresetStore.shared.remove(own.id)
        try await page(.folders, "folders", large)
        try await page(.folders, "folders-small", small)
        store.folders.map(\.id).forEach(store.remove)

        let controller = QueueController.shared, queue = controller.queue
        controller.add([folder.url])
        try await until { queue.jobs.count == 5 && !queue.jobs.contains { $0.state == .reading } }
        let job = { (name: String) in queue.jobs.first { $0.source.lastPathComponent.hasPrefix(name) }! }
        controller.selection = Set(queue.jobs.filter { $0.info?.kind == .video }.map(\.id))
        try await page(.all, "join", large)

        let wide = job("Beach, morning"), tall = job("From"), photo = job("Photo")
        queue.changeOptions(wide.id) { $0.crop = CropArea(x: 0.25, y: 0.1, width: 0.4, height: 0.8) }
        try await draw("crop", CropSheet(job: wide, info: wide.info!).themed(), NSSize(width: 760, height: 520))
        queue.change([tall.id]) { $0.video.rotation = 90 }
        queue.changeOptions(tall.id) { $0.crop = CropArea(x: 0, y: 0, width: 1, height: 0.25) }
        try await draw("crop-turned", CropSheet(job: tall, info: tall.info!).themed(), NSSize(width: 760, height: 520))
        try await draw("crop-picture", CropSheet(job: photo, info: photo.info!).themed(), NSSize(width: 760, height: 488))

        func inspector(_ name: String, _ id: UUID, height: CGFloat = 900) async throws {
            controller.selection = [id]
            try await draw("settings-of-\(name)", Inspector().themed(), NSSize(width: 272, height: height))
        }
        queue.change([wide.id]) { $0.speed = 1.5; $0.audio.loudness = -14 }
        try await inspector("cropped", wide.id)
        queue.change([job("Interview").id]) { $0.speed = 0.75; $0.audio.loudness = -16 }
        try await inspector("sound-changed", job("Interview").id)
        queue.changeOptions(tall.id) { $0.cut = TimeRangeCut(start: 2, end: 6, mode: .fast) }
        try await inspector("fast-cut", tall.id)
        queue.changeOptions(tall.id) { $0 = FileOptions() }
        controller.join(Set(queue.jobs.filter { $0.info?.kind == .video }.map(\.id)))
        try await page(.all, "joined", large)
        try await page(.all, "joined-small", small)
        try await inspector("joined", controller.selection.first!)
        await queue.shutDown()
        controller.remove(Set(queue.jobs.map(\.id)))
    }

    /// Several parts, names, arguments of one's own and JPEG XL.
    @Test func renderParts() async throws {
        let languageBefore = UserDefaults.standard.string(forKey: "languagePreference")
        defer { UserDefaults.standard.set(languageBefore, forKey: "languagePreference") }
        let folder = try Folder()
        try await clip(folder.file("Match, second half.mov"), "-f lavfi -i gradients=s=1280x720:r=30:d=90:c0=0xd8e8b8:c1=0x47693b:nb_colors=2:speed=0.02 -f lavfi -i sine=440:d=90 -c:v h264_videotoolbox -b:v 5M -c:a aac_at")
        try await clip(folder.file("Interview.wav"), "-f lavfi -i anoisesrc=d=3000:a=0.2 -ac 1 -ar 16000")
        try await clip(folder.file("Photo.jpg"), "-f lavfi -i gradients=s=2400x1600:c0=0xf6e7a8:c1=0x414a86:nb_colors=2 -frames:v 1")
        let controller = QueueController.shared, queue = controller.queue
        controller.add([folder.url])
        try await until { queue.jobs.count == 3 && queue.jobs.allSatisfy { $0.state == .ready } }
        let job = { (name: String) in queue.jobs.first { $0.source.lastPathComponent.hasPrefix(name) }! }
        let film = job("Match"), sound = job("Interview"), photo = job("Photo")
        queue.assemble(film.id, from: [TimeRangeCut(start: 6, end: 21), TimeRangeCut(start: 30, end: 52), TimeRangeCut(start: 70, end: 84.5)])
        try await draw("cut-parts", CutSheet(job: film, info: film.info!).themed(), NSSize(width: 760, height: 508))
        try await draw("cut-sound", CutSheet(job: sound, info: sound.info!).themed(), NSSize(width: 760, height: 436))
        queue.change([film.id]) { $0.ffmpegArguments = "-vf hue=s=0 -metadata title='Match'" }
        controller.selection = [film.id]
        try await draw("settings-of-parts", Inspector().themed(), NSSize(width: 272, height: 900))
        for (name, text) in [("arguments", "-vf hue=s=0 -metadata title='Match'"), ("arguments-wrong", "-vf movie=x.mp4")] {
            try await draw(name, ArgumentsEditor(text: text) { _ in }.themed(), NSSize(width: 360, height: 270))
        }
        queue.apply(Preset.builtIn("jpeg-xl-lossless")!, to: [photo.id])
        controller.selection = [photo.id]
        try await draw("settings-of-jxl", Inspector().themed(), NSSize(width: 272, height: 620))
        SettingsStore.shared.settings.nameTemplate = "{date} {name} ({size})"
        try await page(.settings, "settings-names", NSSize(width: 920, height: 1250))
        SettingsStore.shared.settings.nameTemplate = nil
        controller.divide(film.id, into: (0..<3).map { TimeRangeCut(start: Double($0) * 30, end: Double($0 + 1) * 30, mode: .fast) })
        try await until { queue.jobs.filter { $0.options.partNumber != nil }.allSatisfy { $0.estimate != nil } }
        try await page(.all, "divided", large)
        await queue.shutDown()
        controller.remove(Set(queue.jobs.map(\.id)))
    }

    /// What doesn't go into the new file.
    @Test func renderLeftOut() async throws {
        let languageBefore = UserDefaults.standard.string(forKey: "languagePreference")
        defer { UserDefaults.standard.set(languageBefore, forKey: "languagePreference") }
        let folder = try Folder(), image = { (size: String) in "-f lavfi -i gradients=s=\(size):c0=0xf6e7a8:c1=0x414a86:nb_colors=2 -frames:v 1" }
        try await clip(folder.file("Screen.mov"), "-f lavfi -i gradients=s=5120x1440:r=30:d=4:c0=0xd8e8b8:c1=0x47693b:nb_colors=2 -c:v hevc_videotoolbox -b:v 12M -tag:v hvc1")
        for name in ["Contract.tiff", "Photo.jpg"] { try await clip(folder.file(name), image("1600x1200")) }
        let controller = QueueController.shared, queue = controller.queue
        controller.add([folder.url])
        try await until { queue.jobs.count == 3 && queue.jobs.allSatisfy { $0.state == .ready } }
        let job = { (name: String) in queue.jobs.first { $0.source.lastPathComponent.hasPrefix(name) }! }
        job("Contract").info?.pageCount = 12
        job("Photo").info?.gainMap = .gray
        job("Screen").info?.subtitles = [SubtitleStream(codec: "hdmv_pgs_subtitle"), SubtitleStream(codec: "dvd_subtitle")]
        queue.apply(Preset.builtIn("png")!, to: [job("Photo").id])
        controller.selection = [job("Screen").id]
        try await page(.all, "left-out", large)
        try await page(.all, "left-out-small", small)
        controller.remove(Set(queue.jobs.map(\.id)))
    }

    /// The panel for files from Finder, and what came with it: covers, films of one picture, icons, subtitles.
    @Test func renderQuickPicker() async throws {
        let languageBefore = UserDefaults.standard.string(forKey: "languagePreference")
        defer { UserDefaults.standard.set(languageBefore, forKey: "languagePreference") }
        let folder = try Folder(), image = { (size: String) in "-f lavfi -i gradients=s=\(size):c0=0xf6e7a8:c1=0x414a86:nb_colors=2 -frames:v 1" }
        try folder.write("Lines.srt", "1\n00:00:01,000 --> 00:00:02,000\nHello\n")
        try await clip(folder.file("Beach trip with everyone, the second day.mov"), "-f lavfi -i gradients=s=1920x1080:r=30:d=12:c0=0x8fd3f4:c1=0x2b6f8a:nb_colors=2 -f lavfi -i sine=440:d=12 -i \(folder.file("Lines.srt").path) -map 0 -map 1 -map 2 -c:v hevc_videotoolbox -b:v 12M -tag:v hvc1 -c:a aac_at -c:s mov_text")
        for name in ["Morning.jpg", "Noon.jpg", "Night.jpg"] { try await clip(folder.file(name), image("2400x1800")) }
        try await clip(folder.file("plain.mp3"), "-f lavfi -i sine=440:d=70 -ac 2 -b:a 192k")
        try await clip(folder.file("Evening song.mp3"), "-i \(folder.file("plain.mp3").path) -i \(folder.file("Noon.jpg").path) -map 0 -map 1 -c copy -disposition:v attached_pic")
        try folder.write("Logo.svg", "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'><circle cx='12' cy='12' r='11' fill='#2b6f8a'/><path d='M7 17V7h10v3h-6v2h5v3h-5v2z' fill='#fff'/></svg>")
        let controller = QueueController.shared, queue = controller.queue, film = folder.file("Beach trip with everyone, the second day.mov"), song = folder.file("Evening song.mp3")
        let own = PresetStore.shared.add(name: "Gửi mẹ xem trên TV", settings: Preset.builtIn("older-devices")!.settings)
        defer { PresetStore.shared.remove(own.id) }

        func panel(_ name: String, _ files: [URL], height: CGFloat) async throws {
            let picker = QuickPicker()
            picker.read(files)
            try await until { picker.phase != .reading }
            try await draw("quick-\(name)", QuickPickerView(picker: picker), NSSize(width: QuickPickerView.width, height: height))
        }
        try await panel("film", [film], height: 480)
        try await panel("song", [song], height: 300)
        try await panel("pictures", ["Morning.jpg", "Noon.jpg", "Night.jpg"].map(folder.file), height: 340)
        try await panel("mixed", [film, folder.file("Noon.jpg")], height: 220)
        try await panel("picture-and-song", [folder.file("Noon.jpg"), song], height: 260)
        try await panel("useless", [try folder.write("Notes.docx")], height: 180)
        let working = QuickPicker()
        working.read([film])
        try await until { working.phase != .reading }
        try await draw("quick-reading", QuickPickerView(picker: QuickPicker()), NSSize(width: QuickPickerView.width, height: 220))
        working.choose(Preset.builtIn("web"))
        try await until { working.fraction > 0.05 }
        controller.togglePause()
        try await draw("quick-paused", QuickPickerView(picker: working), NSSize(width: QuickPickerView.width, height: 160))
        controller.togglePause()
        try await draw("quick-working", QuickPickerView(picker: working), NSSize(width: QuickPickerView.width, height: 160))
        try await until { working.hasEnded }
        try await draw("quick-done", QuickPickerView(picker: working), NSSize(width: QuickPickerView.width, height: 160))
        controller.remove(Set(queue.jobs.map(\.id)))

        for group in [PresetGroup.audio, .image, .subtitles] { try await draw("presets-\(group)", BuiltInPresetsPage(group: group).themed(), NSSize(width: 1000, height: group == .image ? 760 : 460)) }
        controller.add([film, song, folder.file("plain.mp3"), folder.file("Noon.jpg"), folder.file("Logo.svg"), folder.file("Lines.srt")])
        try await until { queue.jobs.count == 6 && !queue.jobs.contains { $0.state == .reading } }
        func inspector(_ name: String, _ job: ConversionJob, height: CGFloat = 760) async throws {
            controller.selection = [job.id]
            try await draw("settings-of-\(name)", Inspector().themed(), NSSize(width: 272, height: height))
        }
        let jobs = queue.jobs
        try await inspector("song", jobs[1], height: 640)
        queue.change([jobs[1].id]) { $0.audio.keepsSound = true }
        queue.changeOptions(jobs[1].id) { $0.cover = .replace(folder.file("Morning.jpg")) }
        try await inspector("song-kept", jobs[1], height: 640)
        controller.showOwnCover(with: [jobs[1].id])
        try await inspector("still-film", jobs[1], height: 860)
        queue.change([jobs[3].id]) { $0.image.maxBytes = 500_000 }
        try await inspector("picture-under", jobs[3])
        queue.apply(Preset.builtIn("icns")!, to: [jobs[4].id])
        try await inspector("icon", jobs[4], height: 560)
        queue.apply(Preset.builtIn("pdf")!, to: [jobs[3].id])
        try await inspector("pdf", jobs[3])
        try await inspector("subtitles", jobs[5], height: 360)
        queue.apply(Preset.builtIn("vtt")!, to: [jobs[0].id])
        try await inspector("subtitles-of-film", jobs[0], height: 560)
        queue.apply(Preset.builtIn("ringtone")!, to: [jobs[2].id])
        controller.selection = [jobs[2].id, jobs[3].id]
        try await page(.all, "new-kinds", large)
        try await page(.all, "new-kinds-small", small)
        controller.remove(Set(queue.jobs.map(\.id)))
    }

    /// Films from pictures, and pictures out of films.
    @Test func renderPictures() async throws {
        let languageBefore = UserDefaults.standard.string(forKey: "languagePreference")
        defer { UserDefaults.standard.set(languageBefore, forKey: "languagePreference") }
        let folder = try Folder(), harbour = folder.file("Harbour at dawn")
        let sky = { (size: String, rate: Int, seconds: Int, colors: String) in "-f lavfi -i gradients=s=\(size):r=\(rate):d=\(seconds):\(colors):nb_colors=2:speed=0.02" }
        try FileManager.default.createDirectory(at: harbour, withIntermediateDirectories: true)
        try await clip(harbour.appendingPathComponent("IMG_%04d.jpg"), sky("4000x3000", 30, 4, "c0=0xf9c9a7:c1=0x7a4a63"))
        try await clip(harbour.appendingPathComponent("IMG_%04d.jpg"), sky("3000x4000", 30, 1, "c0=0xf9c9a7:c1=0x7a4a63") + " -frames:v 12 -start_number 121")
        for number in [50, 51, 120] { try FileManager.default.removeItem(at: harbour.appendingPathComponent(String(format: "IMG_%04d.jpg", number))) }
        for number in 1...40 { try folder.write(String(format: "Harbour at dawn/IMG_%04d.dng", number)) }
        try folder.write("Harbour at dawn/Notes.txt")
        try await clip(folder.file("Harbour, evening.mov"), sky("1920x1080", 30, 20, "c0=0x8fd3f4:c1=0x2b6f8a") + " -c:v hevc_videotoolbox -profile:v main10 -pix_fmt p010le -b:v 12M -tag:v hvc1")
        for (name, colors) in [("Morning", "c0=0xf9c9a7:c1=0x7a4a63"), ("Noon", "c0=0x8fd3f4:c1=0x2b6f8a"), ("Night", "c0=0x2b2f63:c1=0x414a86")] {
            try await clip(folder.file("\(name).jpg"), sky("2400x1800", 1, 1, colors) + " -frames:v 1")
        }

        let controller = QueueController.shared, queue = controller.queue
        try await draw("presets-frames", BuiltInPresetsPage(group: .frames).themed(), NSSize(width: 1000, height: 420))
        try await draw("presets-animation", BuiltInPresetsPage(group: .animation).themed(), NSSize(width: 1000, height: 300))
        controller.add(["Morning", "Noon", "Night"].map { folder.file("\($0).jpg") })
        try await until { queue.jobs.count == 3 && queue.jobs.allSatisfy { $0.state == .ready } }
        controller.selection = Set(queue.jobs.map(\.id))
        try await page(.all, "make-one-video", large)
        controller.remove(controller.selection)

        controller.makeFilm(from: [harbour])
        controller.add([folder.file("Harbour, evening.mov")])
        try await until { queue.jobs.count == 2 && queue.jobs.allSatisfy { $0.state == .ready } }
        let film = queue.jobs[0], source = queue.jobs[1]
        queue.apply(Preset.builtIn("smaller")!, to: [film.id])
        queue.apply(Preset.builtIn("every-frame")!, to: [source.id])
        queue.change([source.id]) { $0.frames?.mode = .oneIn(10) }
        try await until { source.frames != nil }
        controller.selection = [film.id]
        try await page(.all, "pictures-ready", large)
        try await page(.all, "pictures-ready-small", small)

        func inspector(_ name: String, _ id: UUID, height: CGFloat = 900) async throws {
            controller.selection = [id]
            try await draw("settings-of-\(name)", Inspector().themed(), NSSize(width: 272, height: height))
        }
        try await inspector("sequence", film.id, height: 1240)
        queue.changeOptions(film.id) { $0.sequence?.settings.speed = .secondsPerPicture(2); $0.sequence?.settings.fillsFrame = true; $0.sequence?.settings.usesRaw = true; $0.audio = .replace(folder.file("Song.m4a")) }
        try await inspector("sequence-slow", film.id, height: 1300)
        queue.apply(Preset.builtIn("transparent")!, to: [film.id])
        try await inspector("sequence-transparent", film.id, height: 1300)
        queue.apply(Preset.builtIn("gif")!, to: [film.id])
        queue.changeOptions(film.id) { $0.sequence?.settings.speed = .length(1); $0.sequence?.settings.shape = .square; $0.sequence?.settings.usesRaw = false }
        try await inspector("sequence-gif", film.id, height: 1000)
        for (name, mode) in [("few", FrameSettings.Mode.oneIn(10)), ("second", .perSecond(1)), ("scenes", .scenes(0.3)), ("keys", .keyFrames), ("moment", .moment(7.4))] {
            queue.change([source.id]) { $0.frames?.mode = mode }
            if name == "scenes" { queue.change([source.id]) { $0.setFormat(.webp) } } else { queue.change([source.id]) { $0.setFormat(.png) } }
            try await until { source.frames != nil }
            try await inspector("frames-\(name)", source.id)
        }

        // Every state the lines can be in.
        queue.apply(Preset.builtIn("smaller")!, to: [film.id])
        queue.changeOptions(film.id) { $0.sequence?.settings = SequenceSettings(); $0.audio = .all }
        queue.change([source.id]) { $0.frames?.mode = .oneIn(10) }
        controller.start()
        try await until { !queue.isWorking }
        controller.selection = []
        try await page(.all, "pictures-done", large)
        queue.apply(Preset.builtIn("smaller")!, to: [film.id])
        queue.change([source.id]) { $0.frames?.mode = .every }
        film.state = .running
        film.progress = ConversionProgress(fraction: 0.41, speed: 1.7, secondsLeft: 12)
        source.state = .running
        source.progress = ConversionProgress(fraction: 0.2, speed: 6, secondsLeft: 4, expectedBytes: 300_000_000)
        try await page(.all, "pictures-working", large)
        film.state = .failed(.picture(name: "IMG_0412.HEIC"))
        source.state = .ready
        (source.frames, source.freeBytes, source.origin) = (FrameEstimate(files: 21_720, bytes: 96_000_000_000), 58_000_000_000, .user)
        try await page(.all, "pictures-no-room", small)
        (source.frames, source.freeBytes, source.origin) = (FrameEstimate(files: 216_000, bytes: 122_000_000_000), 412_000_000_000, .watchedFolder)
        film.info = nil
        film.options.sequence = nil
        film.state = .reading
        film.found = ("Harbour at dawn", 10_000)
        try await page(.all, "pictures-waiting", small)
        try await draw("confirm-pictures", LargeOutputConfirm(job: source), NSSize(width: 440, height: 244))
        await queue.shutDown()
        controller.remove(Set(queue.jobs.map(\.id)))
    }
}
