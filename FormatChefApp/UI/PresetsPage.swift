import FormatChefCore
import SwiftUI
import UniformTypeIdentifiers

/// The built-in presets, as cards named after what they are for. The one with the mark is what new files get.
struct BuiltInPresetsPage: View {
    @State private var group: PresetGroup

    init(group: PresetGroup = .video) { _group = State(initialValue: group) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Group {
                    if group == .frames { Text("Pick by what the file is for. These make a folder of pictures out of a video.") } else { Text("Pick by what the file is for. New files get the one with the mark.") }
                }
                .foregroundStyle(Theme.secondaryText)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(presets) { preset in PresetCard(preset: preset, kind: kind) }
                    if group == .video { UnderASizeCard(kind: .video) }
                    if group == .image { UnderASizeCard(kind: .image) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) {
                ToolbarTabs("Kind", selection: $group, tabs: PresetGroup.allCases) { $0.title }
            }
        }
    }

    private var presets: [Preset] { Preset.builtIn.filter { PresetGroup($0) == group && !$0.isUnderASize } }
    /// Moving pictures are made from videos, and frames are taken out of them.
    private var kind: MediaKind { switch group { case .video, .animation, .frames: .video; case .audio: .audio; case .image: .image; case .subtitles: .subtitles } }
}

extension Preset {
    var isUnderASize: Bool { id.hasPrefix("under-") || id.hasPrefix("picture-under-") }

    /// What the new file may weigh: 25 and "MB".
    var limit: (number: Int64, unit: String)? {
        var limit: Int64?
        if settings.format.family == .image { limit = settings.image.maxBytes } else if case .targetSize(let bytes) = settings.video.rate, settings.format.family == .video { limit = bytes }
        return limit.map { $0 < 1_000_000 ? ($0 / 1000, "KB") : ($0 / 1_000_000, "MB") }
    }

    var note: LocalizedStringKey? {
        switch id {
        case "plays-everywhere": "Phones, computers, browsers. A film that already fits is only repacked."
        case "smaller": "The same look in less room. For newer devices."
        case "smallest": "Takes the longest. For new devices and for keeping."
        case "older-devices": "For televisions, car screens and phones that refuse other files."
        case "editing": "Large, and quick to work with in Final Cut Pro and others."
        case "transparent": "What is see-through stays so. Large, for Final Cut Pro and others."
        case "web": "For a page of your own."
        case "transparent-web": "What is see-through stays so, also in a browser. Small."
        case "avi": "For DVD players, car radios and picture frames from before H.264."
        case "ts": "For television, recorders and media servers that ask for it."
        case "container-only": "Takes seconds, and not a pixel changes."
        case "gif": "Moves everywhere, also in mail. For a few seconds."
        case "animated-webp": "Smaller than a GIF and with all colours. For the web and chats."
        case "apng": "Loses nothing, and keeps what is see-through. Larger than the others."
        case "mp3": "Plays on anything."
        case "m4a": "Better than MP3 at the same size. For Apple devices and most others."
        case "opus": "The smallest at the same sound. For voice and the web."
        case "flac": "Keeps every detail, in less room than WAV."
        case "alac": "Keeps every detail, in the Music app too."
        case "wav": "Uncompressed. For editing sound."
        case "aiff": "Uncompressed, as Apple's programs write it."
        case "ogg": "For games and free programs. Plays in browsers too."
        case "wavpack": "Keeps every detail, like FLAC, and sound of more than 24 bits."
        case "ac3": "Surround sound for home cinemas and discs."
        case "ringtone": "The first 40 seconds, or the part you cut out."
        case "srt": "The one every player knows."
        case "vtt": "For videos on web pages."
        case "ass": "With fonts, colours and places, for programs that use them."
        case "jpeg": "Opens everywhere. For photos."
        case "png": "Keeps every pixel, and what is see-through. For screenshots and drawings."
        case "heic": "Smaller than a JPEG. For Apple devices."
        case "webp": "Smaller than a JPEG. For the web."
        case "avif": "Often the smallest. For new browsers."
        case "jpeg-xl": "Smaller than a JPEG at the same look. For Apple devices from 2023 on."
        case "jpeg-xl-lossless": "A JPEG gets about a fifth smaller, and the very same file can be had back."
        case "tiff": "Keeps every pixel. For print and editing."
        case "every-frame": "Not one is left out. For editing, effects and measuring."
        case "picture-every-second": "To look through a film, or to find one moment."
        case "picture-of-each-scene": "One picture each time the film cuts to something else."
        case "web-image": "At most 1920 pixels, without place and camera."
        case "pdf": "One page for each picture. To print or send."
        case "ico": "Seven sizes in one file, from 16 to 256 pixels. Also for favicons."
        case "icns": "Every size macOS asks for, up to 1024 pixels."
        case "jp2": "For archives, cinema and medicine, which ask for it."
        case "psd": "One layer, for Photoshop and others like it."
        case "bmp": "Uncompressed. For old programs and devices."
        default: nil
        }
    }
}

private struct PresetCard: View {
    let preset: Preset
    let kind: MediaKind
    private let controller = QueueController.shared

    var body: some View {
        let isDefault = controller.preset(for: kind).id == preset.id
        Button { controller.setPreset(preset, for: kind) } label: {
            VStack(alignment: .leading, spacing: 9) {
                PresetHeading(preset: preset, isDefault: isDefault, kind: kind)
                if let note = preset.note {
                    Text(note).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 84, maxHeight: .infinity, alignment: .topLeading)
            .padding(13)
            .background(isDefault ? Theme.selection : Theme.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(isDefault ? Theme.accentText : Theme.line))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isDefault ? .isSelected : [])
        .help("Use for new files")
    }
}

private struct PresetHeading: View {
    let preset: Preset
    let isDefault: Bool
    let kind: MediaKind

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PresetSymbol(name: preset.systemImage)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: preset.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).multilineTextAlignment(.leading)
                Text(verbatim: preset.summary).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
                if isDefault { DefaultMark(kind: kind).padding(.top, 3) }
            }
            Spacer(minLength: 0)
        }
    }
}

private struct PresetSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.accentText)
            .frame(width: 30, height: 30)
            // On a card that is chosen as well, which has the colour of the selection itself.
            .background(Theme.accent.opacity(0.2), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

private struct DefaultMark: View {
    let kind: MediaKind

    var body: some View {
        Label(title, systemImage: "checkmark")
            .labelStyle(.titleAndIcon)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.accentText)
    }

    private var title: LocalizedStringKey {
        switch kind { case .video: "For new videos"; case .audio: "For new sound"; case .image: "For new pictures"; case .subtitles: "For new subtitles" }
    }
}

/// Four presets that differ in one number are one card.
private struct UnderASizeCard: View {
    let kind: MediaKind
    private let controller = QueueController.shared

    var body: some View {
        let chosen = controller.preset(for: kind)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                PresetSymbol(name: "scalemass")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Under a size").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(verbatim: kind == .image ? "JPEG" : "MP4 · H.264 · AAC").font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText)
                    if chosen.isUnderASize { DefaultMark(kind: kind).padding(.top, 3) }
                }
            }
            Text("Never over the limit. The picture gets smaller when it has to.").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            HStack(spacing: 6) {
                let presets = Preset.builtIn.filter { $0.isUnderASize && PresetGroup($0) == (kind == .image ? .image : .video) }
                ForEach(presets) { preset in
                    let isChosen = preset.id == chosen.id
                    Button { controller.setPreset(preset, for: kind) } label: {
                        Text(verbatim: "\(preset.limit?.number ?? 0)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(isChosen ? Theme.onAccent : Theme.text)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(isChosen ? Theme.accent : Theme.well, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: preset.title))
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                    // Once after all that are counted in it.
                    if let unit = preset.limit?.unit, unit != presets.drop(while: { $0.id != preset.id }).dropFirst().first?.limit?.unit {
                        Text(verbatim: unit).font(.system(size: 11.5)).foregroundStyle(Theme.secondaryText).padding(.trailing, 4).accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 84, maxHeight: .infinity, alignment: .topLeading)
        .padding(13)
        .background(chosen.isUnderASize ? Theme.selection : Theme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(chosen.isUnderASize ? Theme.accentText : Theme.line))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Yours

struct OwnPresetsPage: View {
    private let store = PresetStore.shared
    @State private var renamed: Preset?
    @State private var newName = ""
    @State private var removed: Preset?
    @State private var message: Text?

    var body: some View {
        Group {
            if store.isLocked {
                empty("The file with your presets can't be read", "It is left alone, so nothing in it is lost: \(AppPaths.presets.path)", "exclamationmark.triangle")
            } else if store.own.isEmpty {
                empty("No presets of your own yet", "Change the settings of a file in the queue, then choose Save as a Preset in the menu above them.", "person")
            } else {
                ScrollView {
                    VStack(spacing: 10) { ForEach(store.own) { row($0) } }.padding(16)
                }
            }
        }
        .toolbar {
            ToolbarGap()
            ToolbarItemGroup(placement: .primaryAction) {
                Button { importPresets() } label: { Label("Import…", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon).padding(.horizontal, 6) }
                    .disabled(store.isLocked)
                Button { export(store.own, name: "FormatChef presets") } label: { Label("Export all…", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon).padding(.horizontal, 6) }
                    .disabled(store.own.isEmpty)
            }
        }
        .alert("Rename", isPresented: Binding(get: { renamed != nil }, set: { if !$0 { renamed = nil } }), presenting: renamed) { preset in
            TextField("Name", text: $newName)
            Button("Rename") { store.rename(preset.id, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete this preset?", isPresented: Binding(get: { removed != nil }, set: { if !$0 { removed = nil } }), presenting: removed) { preset in
            Button("Delete", role: .destructive) { store.remove(preset.id) }
            Button("Cancel", role: .cancel) {}
        } message: { preset in Text(verbatim: preset.name) }
        .alert(message ?? Text(verbatim: ""), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    private func empty(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, _ systemImage: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.system(size: 30)).foregroundStyle(Theme.accentText).accessibilityHidden(true)
            Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.text)
            Text(detail).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ preset: Preset) -> some View {
        HStack(spacing: 12) {
            PresetSymbol(name: preset.systemImage)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: preset.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(verbatim: Words.summary(preset.settings)).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                ForEach(kinds(usedFor: preset), id: \.self) { DefaultMark(kind: $0) }
            }
            Spacer(minLength: 8)
            Menu {
                ForEach(MediaKind.allCases.filter { PresetGroup.possible(for: $0).contains(PresetGroup(preset)) }, id: \.self) { kind in
                    Button(kind == .video ? "Use for New Videos" : kind == .audio ? "Use for New Sound" : kind == .image ? "Use for New Pictures" : "Use for New Subtitles") { QueueController.shared.setPreset(preset, for: kind) }
                }
                Divider()
                Button("Rename…") { newName = preset.name; renamed = preset }
                Button("Export…") { export([preset], name: preset.name) }
                Divider()
                Button("Delete…", role: .destructive) { removed = preset }
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(Theme.secondaryText)
            .accessibilityLabel("More")
        }
        .padding(13)
        .card()
    }

    private func kinds(usedFor preset: Preset) -> [MediaKind] { MediaKind.allCases.filter { QueueController.shared.preset(for: $0).id == preset.id } }

    // MARK: - Files

    private func importPresets() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do {
            let count = try store.importPresets(from: file)
            message = count == 0 ? Text("Everything in this file is here already") : Text("Added: \(count)")
        } catch PresetFile.ReadError.newerVersion {
            message = Text("This file was made by a newer FormatChef. Update this one first.")
        } catch {
            message = Text("There are no presets in this file")
        }
    }

    private func export(_ presets: [Preset], name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-")
        guard panel.runModal() == .OK, let file = panel.url else { return }
        do { try store.export(presets, to: file) } catch { message = Text(verbatim: error.localizedDescription) }
    }
}
