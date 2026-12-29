import FormatChefCore
import SwiftUI

/// The folders whose new files are converted by themselves, and the two other ways to convert without opening the window.
struct WatchedFoldersPage: View {
    private let store = WatchedFolders.shared
    @State private var message: LocalizedStringKey?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("What is put into these folders is converted right away. What was in them before is left alone.").foregroundStyle(Theme.secondaryText)
                if store.folders.isEmpty {
                    nothing
                } else {
                    ForEach(store.folders) { WatchedFolderCard(folder: $0, message: $message) }
                    Text("This goes on for as long as FormatChef runs, with its window closed too. What came in meanwhile is converted when it is opened again.")
                        .font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                }
                Text("From other apps").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 8).accessibilityAddTraits(.isHeader)
                VStack(spacing: 12) {
                    tip("Finder", "Click a file with the right button, then choose Quick Actions › Convert with FormatChef. If it isn't there, turn it on under Quick Actions › Customize…", "cursorarrow.click.2")
                    tip("Shortcuts", "The action Convert Files takes files and a preset, and hands the new files on to the next action. Make Video from Pictures makes one video from many pictures.", "square.2.layers.3d")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .toolbar {
            ToolbarGap()
            ToolbarItem(placement: .primaryAction) {
                Button(action: add) { Label("Watch a folder", systemImage: "plus").labelStyle(.titleAndIcon).padding(.horizontal, 6) }
            }
        }
        .alert(message.map { Text($0) } ?? Text(verbatim: ""), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
    }

    private var nothing: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder.badge.gearshape").font(.system(size: 30)).foregroundStyle(Theme.accentText).accessibilityHidden(true)
            Text("No folder is watched yet").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.text)
            Text("Choose the folder your screen recordings, downloads or camera files end up in.").foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).frame(maxWidth: 380)
            MainButton("Watch a folder…", systemImage: "plus", action: add).controlSize(.large).padding(.top, 6)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .card()
    }

    private func tip(_ title: String, _ text: LocalizedStringKey, _ systemImage: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: systemImage).font(.system(size: 15)).foregroundStyle(Theme.accentText).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(text).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .card()
        .accessibilityElement(children: .combine)
    }

    private func add() {
        guard let folder = chooseFolder() else { return }
        do { try store.add(folder) } catch { message = error.message }
    }
}

private struct WatchedFolderCard: View {
    let folder: WatchedFolder
    @Binding var message: LocalizedStringKey?
    private let store = WatchedFolders.shared
    private let presets = PresetStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "folder").font(.system(size: 15, weight: .medium)).foregroundStyle(folder.isOn ? Theme.accentText : Theme.secondaryText)
                    .frame(width: 30, height: 30)
                    .background((folder.isOn ? Theme.accent : Theme.track).opacity(0.2), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name(folder.path)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(verbatim: (folder.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: folder.path))
                Spacer(minLength: 8)
                Toggle("Watch this folder", isOn: Binding(get: { folder.isOn }, set: { store.setOn($0, folder.id) })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                Menu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                    Divider()
                    Button("Stop Watching") { store.remove(folder.id) }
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
            .padding(.bottom, 11)
            row("Preset") {
                Menu {
                    Toggle("As for other new files", isOn: Binding(get: { folder.presetID == nil }, set: { _ in store.setPreset(nil, of: folder.id) }))
                    PresetMenuItems(groups: PresetGroup.allCases, chosen: folder.presetID) { store.setPreset($0.id, of: folder.id) }
                } label: {
                    if folder.presetID == nil {
                        Text("As for other new files")
                    } else if let preset = presets.preset(folder.presetID) {
                        Text(verbatim: preset.title)
                    } else {
                        Text("Choose a preset")
                    }
                }
                .fixedSize()
            }
            row("New files go") {
                Button(action: chooseOutput) {
                    Text(verbatim: folder.output.hasPrefix(folder.path + "/") ? name(folder.path) + " › " + String(folder.output.dropFirst(folder.path.count + 1)) : (folder.output as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                }
                .help(Text(verbatim: folder.output))
            }
            if folder.isOn, store.missing.contains(folder.id) {
                warning("This folder isn't there now. Watching goes on when it is back.")
            } else if store.lacksPreset(folder) {
                warning("Its preset was deleted. Nothing is converted until you choose another one.")
            }
        }
        .padding(13)
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: name(folder.path)))
    }

    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    private func row(_ title: LocalizedStringKey, @ViewBuilder control: () -> some View) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12.5)).foregroundStyle(Theme.text).layoutPriority(1)
                Spacer(minLength: 12)
                control().controlSize(.small)
            }
            .frame(minHeight: 36)
        }
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.warning).padding(.top, 6)
    }

    private func chooseOutput() {
        guard let output = chooseFolder() else { return }
        do { try store.setOutput(output, of: folder.id) } catch { message = error.message }
    }
}

@MainActor
private func chooseFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    return panel.runModal() == .OK ? panel.url : nil
}

private extension WatchedFolders.Refusal {
    var message: LocalizedStringKey {
        switch self {
        case .alreadyWatched: "This folder is watched already."
        case .holdsNewFiles: "New files go into this folder, so they would be converted over and over. Choose another one."
        case .unreadable: "This folder can't be read."
        }
    }
}
