import OSMatesDomain
import OSMatesPresentation
import SwiftUI
import UniformTypeIdentifiers

// The clipboard, drag and drop on a Windows or macOS machine, and shares on every machine (ADR-0043, ADR-0045, ADR-0082,
// ADR-0243). The worker opens a share's folder, so macOS may ask the person about OSMatesWorker. An agent sandbox offers
// no clipboard, drag and drop or share (ADR-0082 point 12).
struct SharingPane: View {
    @Bindable var model: MachineSettingsModel
    @Environment(ManagedPolicyModel.self) private var policy: ManagedPolicyModel?
    @State private var showsImporter = false

    var body: some View {
        Form {
            Section {
                if model.offersClipboard, let machine = model.configuration {
                    Picker(
                        selection: Binding(
                            get: { clipboardManaged ? .off : machine.clipboard },
                            set: { sharing in Task { await model.setClipboard(sharing) } })
                    ) {
                        ForEach(ClipboardSharing.allCases, id: \.self) { sharing in
                            Text(verbatim: sharing.title).tag(sharing)
                        }
                    } label: {
                        Text(MachineSettingsItem.clipboard.title)
                    }
                    .disabled(model.isAgentSandbox || clipboardManaged)
                    .accessibilityIdentifier("settings.clipboard")
                    .settingsItem(.clipboard)
                    SettingProblem(model.error(of: .clipboard))
                    if model.isRunning, let clipboard = model.info?.clipboard, clipboard.sharing != .off {
                        Label {
                            Text(verbatim: ClipboardWords.channel(clipboard.channel))
                                .foregroundStyle(.secondary)
                        } icon: {
                            Image(
                                systemName: clipboard.channel.isReady
                                    ? "checkmark.circle.fill" : "clock"
                            )
                            .symbolRenderingMode(.multicolor)
                            .accessibilityHidden(true)
                        }
                        .font(.callout)
                        .accessibilityIdentifier("settings.clipboard.status")
                    }
                } else {
                    Text("Windows, Linux and macOS machines share the clipboard with this Mac.", bundle: .module)
                }
            } header: {
                Text("Clipboard", bundle: .module)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if clipboardManaged {
                        ManagedFooter(identifier: "settings.clipboard")
                    } else if model.offersClipboard, !model.isAgentSandbox {
                        Text(
                            "Both Ways keeps text, images and files synced continuously between this Mac and this machine.",
                            bundle: .module)
                    }
                }
                .foregroundStyle(.primary)
            }
            if model.offersDragAndDrop {
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { model.dragAndDrop && !dragAndDropManaged },
                            set: { on in Task { await model.setDragAndDrop(on) } })
                    ) {
                        Text(MachineSettingsItem.dragAndDrop.title)
                        Text("Drag files between this Mac and the machine’s window.", bundle: .module)
                    }
                    .disabled(model.isAgentSandbox || dragAndDropManaged || model.applying.contains(.dragAndDrop))
                    .accessibilityIdentifier("settings.dragAndDrop")
                    .settingsItem(.dragAndDrop)
                    SettingProblem(model.error(of: .dragAndDrop))
                } footer: {
                    if dragAndDropManaged {
                        ManagedFooter(identifier: "settings.dragAndDrop")
                    }
                }
            }
            Section {
                if model.offersShares {
                    if model.shares.isEmpty {
                        Text(
                            "No shared folders yet. Add a folder on this Mac to share files continuously with this machine without restarting.",
                            bundle: .module
                        )
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("settings.sharing.empty")
                    } else {
                        List(selection: $model.shareSelection) {
                            ForEach(model.shares) { row in
                                ShareRowView(row: row, model: model)
                                    .tag(row.id)
                                    .settingsRecords()
                            }
                        }
                        .contextMenu(forSelectionType: MachineSettingsModel.ShareRow.ID.self) { ids in
                            Button {
                                model.shareSelection = ids.first
                                Task { await model.removeSelectedShare() }
                            } label: {
                                Text("Remove", bundle: .module)
                            }
                            .disabled(ids.isEmpty)
                        }
                        .onDeleteCommand {
                            Task { await model.removeSelectedShare() }
                        }
                        .frame(minHeight: 120)
                        .accessibilityLabel(Text("Shared Folders", bundle: .module))
                    }
                    HStack(spacing: 8) {
                        Button {
                            showsImporter = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .disabled(model.isAgentSandbox || sharesManaged)
                        .accessibilityLabel(Text("Add Shared Folder", bundle: .module))
                        Button {
                            Task { await model.removeSelectedShare() }
                        } label: {
                            Image(systemName: "minus")
                        }
                        .disabled(model.selectedShare == nil)
                        .accessibilityLabel(Text("Remove Shared Folder", bundle: .module))
                        Spacer()
                        if model.shares.isEmpty {
                            Button {
                                showsImporter = true
                            } label: {
                                Text("Add Folder…", bundle: .module)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.isAgentSandbox || sharesManaged)
                            .accessibilityIdentifier("settings.sharing.addFolder")
                        }
                    }
                    .buttonStyle(.borderless)
                    SettingProblem(model.error(of: .newShare))
                } else {
                    Text("Shared folders are for machines in the library.", bundle: .module)
                }
            } header: {
                Text(MachineSettingsItem.sharedFolders.title)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if sharesManaged {
                        ManagedFooter(identifier: "settings.sharing")
                    }
                    if model.isAgentSandbox {
                        Text(
                            "An agent sandbox shares no folders, clipboard or dragged files with this Mac.",
                            bundle: .module
                        )
                        .accessibilityIdentifier("settings.sharing.sandbox")
                    }
                    Text("OSMatesWorker may ask for access to a folder you add.", bundle: .module)
                    if model.error(of: .newShare) != nil {
                        Text(
                            "If macOS denied the folder, allow OSMatesWorker in System Settings > Privacy & Security > Files and Folders.",
                            bundle: .module)
                    }
                }
                .foregroundStyle(.primary)
            }
            .settingsItem(.sharedFolders)
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            Task { await model.addShare(folder: folder) }
        }
        .task { await policy?.refresh() }
    }

    // The machine runs with the clipboard off and no share while the organization's keys say so (ADR-0195).
    private var clipboardManaged: Bool {
        policy?.manages(.allowClipboard) == true
    }

    private var sharesManaged: Bool {
        policy?.manages(.allowShares) == true
    }

    private var dragAndDropManaged: Bool {
        policy?.manages(.allowDragAndDrop) == true
    }
}

// The share's name over its folder, and its Read Only switch named after it, which sends only the flag.
private struct ShareRowView: View {
    let row: MachineSettingsModel.ShareRow
    let model: MachineSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.share.name)
                    Text(
                        verbatim: (row.share.folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
                    )
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                Spacer()
                if row.id.name == model.addingShare?.name.lowercased() {
                    ProgressView {
                        Text("Adding…", bundle: .module)
                    }
                    .controlSize(.small)
                } else if row.isApplying {
                    ProgressView {
                        Text("Applying…", bundle: .module)
                    }
                    .controlSize(.small)
                } else {
                    Toggle(
                        isOn: Binding(
                            get: { row.share.readOnly },
                            set: { readOnly in Task { await model.setReadOnly(readOnly, of: row.share.name) } })
                    ) {
                        Text("Read Only", bundle: .module)
                    }
                    .accessibilityLabel(Text(verbatim: MachineSettingsWords.readOnly(of: row.share.name)))
                }
            }
            if let problem = row.problem {
                Label {
                    Text(verbatim: problem)
                } icon: {
                    Image(systemName: "xmark.octagon.fill")
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                }
            } else if let unmounted = row.unmounted {
                Label {
                    Text(verbatim: MachineSettingsWords.unmounted(unmounted))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                }
            } else if !row.isApplying, row.id.name != model.addingShare?.name.lowercased() {
                if model.isRunning {
                    Label {
                        if let guestPath = row.guestPath, !guestPath.isEmpty {
                            Text("Shared live at \(guestPath)", bundle: .module)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Shared live", bundle: .module)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityHidden(true)
                    }
                    .font(.caption)
                    if let eventsOff = row.eventsOff, !eventsOff.isEmpty {
                        Text(verbatim: eventsOff)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Connects automatically when started", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if row.holdsRepository {
                Label {
                    Text(
                        "Programs in this machine can change files this Mac runs later, such as git hooks and editor tasks. Turn on Read Only, or copy the repository in as a workspace instead.",
                        bundle: .module)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.sharing.repository")
            }
            SettingProblem(model.error(of: .share(row.id.name)))
        }
    }
}
