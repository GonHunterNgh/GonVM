import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import SwiftUI

// How OSMates runs on this Mac: the menu bar extra, a machine's Quit, notifications macOS turned off, and the background
// service that runs the machines, in the library's words and with its buttons (ADR-0232).
public struct GeneralSettingsView: View {
    @Environment(ServiceRegistration.self) private var registration
    @Environment(LibraryModel.self) private var library
    @State private var showsDetails: Bool
    @State private var asksToTurnOff = false
    let notificationsAreOff: Bool

    public init(notificationsAreOff: Bool, showsDetails: Bool = false) {
        self.notificationsAreOff = notificationsAreOff
        _showsDetails = State(initialValue: showsDetails)
    }

    public var body: some View {
        Form {
            MenuBarSection()
            QuitSection()
            ResourceOptimizationSection()
            if notificationsAreOff {
                Section {
                    Label {
                        Text(
                            "Notifications are off for GON VM. Turn them on in System Settings > Notifications.",
                            bundle: .module)
                    } icon: {
                        Image(systemName: "bell.slash")
                    }
                    .accessibilityIdentifier("settings.notificationsOff")
                } header: {
                    Text("Notifications", bundle: .module)
                }
            }
            service
        }
        .formStyle(.grouped)
        .onAppear { registration.refresh() }
    }

    private var state: BackgroundServiceState {
        registration.state(connectionProblem: library.connectionProblem)
    }

    private var service: some View {
        Section {
            ValueRow(BackgroundServiceWords.status(state), identifier: "settings.service.status") {
                Text("Status", bundle: .module)
            }
            if let status = library.status, state == .running {
                ValueRow(status.version, identifier: "settings.service.version") {
                    Text("Version", bundle: .module)
                }
            }
            if state != .running {
                BackgroundServiceExplanation(state)
            }
            // A refused Turn Off leaves it on, answering or not.
            if registration.isEnabled, let failure = registration.unregisterFailure {
                Label {
                    Text(verbatim: BackgroundServiceWords.turnOffFailure(failure))
                } icon: {
                    Image(systemName: "xmark.octagon.fill")
                        .symbolRenderingMode(.multicolor)
                        .accessibilityHidden(true)
                }
                .accessibilityIdentifier("settings.service.turnOffFailure")
            }
            ButtonRow(alignment: .trailing) {
                if registration.isEnabled {
                    Button(BackgroundServiceWords.turnOff) { asksToTurnOff = true }
                        .accessibilityIdentifier("settings.service.turnOff")
                }
                BackgroundServiceButtons(state)
            }
            if let status = library.status, state == .running {
                DisclosureGroup(isExpanded: $showsDetails) {
                    ValueRow(String(status.processIdentifier), identifier: "settings.service.process") {
                        Text("Process ID", bundle: .module)
                    }
                    ValueRow(SettingsWords.networks(status.runningNetworks), identifier: "settings.service.networks") {
                        Text("Running Networks", bundle: .module)
                    }
                } label: {
                    Text("Details", bundle: .module)
                }
                .accessibilityIdentifier("settings.service.details")
            }
        } header: {
            Text(SettingsItem.backgroundService.title)
        } footer: {
            Text(verbatim: BackgroundServiceWords.purpose)
                .foregroundStyle(.primary)
        }
        .settingsItem(.backgroundService)
        .confirmationDialog(
            Text(verbatim: BackgroundServiceWords.turnOffQuestion), isPresented: $asksToTurnOff,
            titleVisibility: .visible
        ) {
            Button(BackgroundServiceWords.turnOffConfirmation, role: .destructive) {
                Task { await registration.unregister() }
            }
        } message: {
            Text(verbatim: BackgroundServiceWords.turnOffMessage)
        }
    }
}

// The menu bar extra, off until the person turns it on here (ADR-0111).
private struct MenuBarSection: View {
    @AppStorage(MenuBarPreference.key) private var showsMenuBarExtra = false

    var body: some View {
        Section {
            Toggle(isOn: $showsMenuBarExtra) {
                Text(SettingsItem.menuBarExtra.title)
                Text(
                    "Lists the machines that run, with quick actions. While it shows, closing the library keeps GON VM open.",
                    bundle: .module
                )
                .foregroundStyle(.primary)
            }
            .accessibilityIdentifier("settings.menuBarExtra")
            .settingsItem(.menuBarExtra)
        } header: {
            Text("Menu Bar", bundle: .module)
        }
    }
}

// What a machine's Quit does and the app-wide performance profile; each worker reads both from the app's defaults
// (ADR-0091).
private struct QuitSection: View {
    @AppStorage(QuitPreference.key) private var quitChoice = QuitChoice.ask
    @AppStorage(PerformanceProfilePreference.key) private var performanceProfile = PerformanceProfile.standard

    var body: some View {
        Section {
            Picker(selection: $quitChoice) {
                ForEach(QuitChoice.allCases, id: \.self) { choice in
                    Text(SettingsWords.quit(choice)).tag(choice)
                }
            } label: {
                Text(SettingsItem.quitChoice.title)
            }
            .accessibilityIdentifier("settings.quitChoice")
            .settingsItem(.quitChoice)
            Picker(selection: $performanceProfile) {
                ForEach(PerformanceProfile.allCases, id: \.self) { profile in
                    Text(SettingsWords.performanceProfile(profile)).tag(profile)
                }
            } label: {
                Text(SettingsItem.performanceProfile.title)
            }
            .accessibilityIdentifier("settings.performanceProfile")
            .settingsItem(SettingsItem.performanceProfile)
        } header: {
            Text("Machines", bundle: .module)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    "Quitting GON VM from its library stops no machine. Quitting a machine, with ⌘Q in its window or from its Dock icon, does what you choose here. Logging out or restarting the Mac never asks: it suspends machines that can be suspended, unless you choose Shut Down.",
                    bundle: .module
                )
                Text(
                    "Light (30 Hz) caps display refresh at 30 Hz and lowers background GPU and disk overhead for all machines on this Mac.",
                    bundle: .module
                )
            }
            .foregroundStyle(.primary)
        }
    }
}

// App-wide RAM reclaim and shutdown compaction toggles stored in shared defaults for workers and osmatesd.
private struct ResourceOptimizationSection: View {
    @AppStorage(MemoryReclaimPreference.windowsBalloonKey, store: SharedAppDefaults.store)
    private var windowsBalloon = false
    @AppStorage(MemoryReclaimPreference.aggressiveIdleReclaimKey, store: SharedAppDefaults.store)
    private var aggressiveIdleReclaim = true
    @AppStorage(AutoCompactPreference.key, store: SharedAppDefaults.store)
    private var autoCompactOnStop = false

    var body: some View {
        Section {
            Toggle(isOn: $windowsBalloon) {
                Text(SettingsItem.windowsMemoryBalloon.title)
            }
            .accessibilityIdentifier("settings.windowsMemoryBalloon")
            .settingsItem(SettingsItem.windowsMemoryBalloon)
            Toggle(isOn: $aggressiveIdleReclaim) {
                Text(SettingsItem.aggressiveIdleMemoryReclaim.title)
            }
            .accessibilityIdentifier("settings.aggressiveIdleMemoryReclaim")
            .settingsItem(SettingsItem.aggressiveIdleMemoryReclaim)
            Toggle(isOn: $autoCompactOnStop) {
                Text(SettingsItem.autoCompactOnStop.title)
            }
            .accessibilityIdentifier("settings.autoCompactOnStop")
            .settingsItem(SettingsItem.autoCompactOnStop)
        } header: {
            Text("Memory & Disk", bundle: .module)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    "Dynamic Windows RAM Reclaim attaches the VirtIO Balloon device for Windows guests with the VirtIO Balloon driver installed (takes effect at next start; Linux always uses it).",
                    bundle: .module)
                Text(
                    "Aggressive Idle RAM Reclaim deepens idle balloon targets after extended inactivity to return more host memory while restoring immediately on activity.",
                    bundle: .module)
                Text(
                    "Auto-compact disk on shut down compacts heavily fragmented disks in the background after clean shut down to reclaim unused APFS space.",
                    bundle: .module)
            }
            .foregroundStyle(.primary)
        }
    }
}
