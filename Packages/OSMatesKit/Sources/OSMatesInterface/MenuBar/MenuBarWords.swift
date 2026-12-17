import Foundation
import OSMatesDomain
import OSMatesPresentation

public enum MenuBarWords {
    // One question names its agent, and its Mac when a paired Mac asks; more say how many.
    public static func questions(_ questions: MenuBarContent.Questions) -> String {
        guard questions.count == 1 else {
            return String(localized: "\(questions.count) questions are waiting…", bundle: .module)
        }
        let agent = AgentWords.name(questions.first.question.client)
        guard let mac = questions.first.macName else {
            return String(localized: "\(agent) asks for permission…", bundle: .module)
        }
        return String(localized: "\(agent) asks for permission on “\(mac)”…", bundle: .module)
    }

    // A paused machine's line says what holds it.
    public static func status(of status: MachineStatus, system: GuestOperatingSystem?) -> String {
        if case .paused(let reason) = status.phase {
            return MachineStatus.pausedTitle(reason)
        }
        return status.phase.title(system: system)
    }

    // Subtle RAM/CPU glance using already-polled live metrics or configured resources (zero extra polling).
    public static func resources(of row: MenuBarContent.Row) -> String? {
        if let usage = row.usage, !usage.isEmpty {
            var parts: [String] = []
            if let memory = usage.memory {
                parts.append(String(localized: "\(MachineMemory.spoken(memory.footprint)) RAM", bundle: .module))
            }
            if let activity = usage.activity, row.item.state == .running {
                parts.append(String(localized: "\(Formats.percent(activity.macCPU)) CPU", bundle: .module))
            }
            if !parts.isEmpty {
                return parts.joined(separator: ", ")
            }
        }
        guard let configuration = row.item.configuration else { return nil }
        let cpus =
            configuration.cpuCount == 1
            ? String(localized: "1 CPU", bundle: .module)
            : String(localized: "\(configuration.cpuCount) CPUs", bundle: .module)
        return String(localized: "\(cpus), \(Formats.size(configuration.memorySize)) RAM", bundle: .module)
    }

    static var finishUpdating: String { String(localized: "Finish Updating GON VM…", bundle: .module) }
    static var waitingForService: String {
        String(localized: "Waiting for the background service…", bundle: .module)
    }
    static var serviceUnavailable: String {
        String(localized: "GON VM can’t reach its background service", bundle: .module)
    }
    static var noneRunning: String { String(localized: "No Machines Running", bundle: .module) }
    static var showLibrary: String { String(localized: "Show Library", bundle: .module) }
}
