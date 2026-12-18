import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// A stopped machine's disk grows by whole GB and never shrinks; the guest grows its volume next start (ADR-0088).
struct StoragePane: View {
    let model: MachineSettingsModel
    @State private var growing: UInt64?

    private var growth: DiskGrowthModel { model.storage }

    var body: some View {
        Form {
            Section {
                if let size = growth.currentSize {
                    LabeledContent {
                        Text(verbatim: Formats.size(size))
                            .foregroundStyle(.primary)
                    } label: {
                        Text("Size", bundle: .module)
                    }
                }
                if let disk = model.info?.disk {
                    LabeledContent {
                        Text(verbatim: Formats.fileSize(disk.allocated))
                            .foregroundStyle(.primary)
                    } label: {
                        Text("On This Mac", bundle: .module)
                    }
                }
                ResourceField(Text("New Size", bundle: .module), size: newSize, in: range)
                    .disabled(growth.availability != .canGrow || growth.isGrowing)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settings.diskSize")
                if growth.isGrowing {
                    LabeledContent {
                        Button {
                            Task { await growth.cancel() }
                        } label: {
                            Text("Cancel", bundle: .module)
                        }
                        .disabled(growth.job == nil)
                    } label: {
                        ProgressView(value: growth.progress?.fraction) {
                            if let message = growth.progress?.message {
                                Text(verbatim: message.description)
                            } else {
                                Text("Growing the Disk…", bundle: .module)
                            }
                        }
                    }
                } else {
                    Button {
                        growing = growth.proposedSize
                    } label: {
                        Text("Grow Disk…", bundle: .module)
                    }
                    .disabled(growth.availability != .canGrow || growth.proposedSize == growth.currentSize)
                    .accessibilityIdentifier("settings.growDisk")
                }
                SettingProblem(growth.problem)
                if let result = growth.result, !result.askedGuestAgain {
                    Text("The disk grew to \(Formats.size(result.after)).", bundle: .module)
                        .accessibilityIdentifier("settings.diskGrew")
                }
            } header: {
                Text(MachineSettingsItem.disk.title)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let note = MachineSettingsWords.storage(growth.availability, of: model.name) {
                        Text(verbatim: note)
                            .accessibilityIdentifier("settings.diskWaits")
                    }
                    if let available = model.info?.disk?.volumeAvailable {
                        Text("This Mac has \(Formats.fileSize(available)) available.", bundle: .module)
                    }
                    if model.info?.snapshots.isEmpty == false {
                        Text(
                            "Snapshots share unchanged blocks with disk.img via APFS copy-on-write. Allocated snapshot file sizes overlap this disk; check Snapshots for the unique space deleting one frees.",
                            bundle: .module)
                    }
                }
                .foregroundStyle(.primary)
            }
            .settingsItem(.disk)
            if let system = model.configuration?.operatingSystem,
                let step = MachineSettingsWords.systemVolume(growth.guestStep, system: system)
            {
                Section {
                    Text(verbatim: step)
                        .accessibilityIdentifier("settings.guestStep")
                    if case .failed = growth.guestStep {
                        Button {
                            Task { await growth.askGuestAgain() }
                        } label: {
                            Text("Try Again at Next Start", bundle: .module)
                        }
                        .disabled(model.isRunning || growth.isGrowing)
                    }
                } header: {
                    Text("System Volume", bundle: .module)
                }
                .settingsItem(member: .disk)
            }
            AutoCompactSection()
        }
        .formStyle(.grouped)
        .alert(
            Text(verbatim: MachineSettingsWords.growQuestion(of: model.name, to: growing ?? 0)),
            isPresented: Binding(get: { growing != nil }, set: { if !$0 { growing = nil } }),
            presenting: growing
        ) { size in
            Button {
                growth.proposedSize = size
                Task { await growth.grow() }
            } label: {
                Text("Grow", bundle: .module)
            }
            .keyboardShortcut(.defaultAction)
            Button(role: .cancel) {
            } label: {
                Text("Cancel", bundle: .module)
            }
        } message: { _ in
            if let current = growth.currentSize, let system = model.configuration?.operatingSystem {
                Text(verbatim: MachineSettingsWords.growDetail(from: current, system: system))
            }
        }
    }

    // Whole GB from a GB over the disk to the room the Mac has; the disk's own size while it cannot grow.
    private var range: ClosedRange<UInt64> {
        if let range = growth.range { return range }
        let current = growth.currentSize ?? 0
        return current...current
    }

    private var newSize: Binding<UInt64> {
        Binding(
            get: { growth.range == nil ? growth.currentSize ?? 0 : growth.proposedSize },
            set: { growth.proposedSize = $0 })
    }
}

// App-wide opt-in disk compaction after clean shut down, read by osmatesd from shared defaults.
private struct AutoCompactSection: View {
    @AppStorage(AutoCompactPreference.key, store: SharedAppDefaults.store) private var autoCompactOnStop = false

    var body: some View {
        Section {
            Toggle(isOn: $autoCompactOnStop) {
                Text(MachineSettingsItem.autoCompactOnStop.title)
            }
            .accessibilityIdentifier("settings.autoCompactOnStop")
            .settingsItem(MachineSettingsItem.autoCompactOnStop)
        } header: {
            Text("Disk Hygiene", bundle: .module)
        } footer: {
            Text(
                "Applies to all machines on this Mac. Compacts heavily fragmented disks in the background after clean shut down to reclaim unused APFS space.",
                bundle: .module
            )
            .foregroundStyle(.primary)
            .accessibilityIdentifier("settings.autoCompactOnStopFooter")
        }
    }
}
