import Foundation
import OSMatesApplication
import OSMatesDomain

extension VirtualMachineToolbox {
    func metrics(_ arguments: [String: JSONValue]) async throws -> MCPToolResult {
        let machine = try await machine(named: arguments)
        let metrics = try await service.readMetrics(of: machine.id)
        var budget = GuestMarkup.Budget()
        let marked = GuestData.bounded(
            try GuestData.json(metrics, marking: GuestFields.guestMetrics), budget: &budget)
        let memoryUsed =
            metrics.memoryTotalBytes >= metrics.memoryAvailableBytes
            ? metrics.memoryTotalBytes - metrics.memoryAvailableBytes : 0
        let diskUsed =
            metrics.diskTotalBytes >= metrics.diskFreeBytes
            ? metrics.diskTotalBytes - metrics.diskFreeBytes : 0
        var lines: [String] = []
        if let cpu = metrics.cpuPercent {
            lines.append(String(format: "CPU: %.1f%%", cpu))
        } else {
            lines.append("CPU: unavailable")
        }
        lines.append(
            "Memory: \(Self.mib(memoryUsed)) MiB used / \(Self.mib(metrics.memoryTotalBytes)) MiB total "
                + "(\(Self.mib(metrics.memoryAvailableBytes)) MiB available)")
        lines.append(
            "Disk: \(Self.gibibytes(diskUsed)) GiB used / \(Self.gibibytes(metrics.diskTotalBytes)) GiB total "
                + "(\(Self.gibibytes(metrics.diskFreeBytes)) GiB free)")
        if !metrics.processes.isEmpty {
            lines.append("Top processes:")
            for process in metrics.processes {
                let cpu = process.cpuPercent.map { String(format: ", %.1f%% CPU", $0) } ?? ""
                let name = GuestMarkup.inline(process.name, budget: &budget)
                lines.append("- PID \(process.pid) \(name): \(Self.mib(process.memoryBytes)) MiB\(cpu)")
            }
        }
        return MCPToolResult(
            content: [.text("\(machine.name) metrics:\n" + lines.joined(separator: "\n"))],
            structuredContent: ["metrics": marked])
    }

    private static func mib(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / Double(1 << 20))
    }
}
