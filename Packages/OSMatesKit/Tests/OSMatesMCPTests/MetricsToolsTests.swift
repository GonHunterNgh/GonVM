import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesMCP

@Suite(.timeLimit(.minutes(1))) struct MetricsToolsTests {
    private static func runningHarness() async throws -> (harness: Harness, control: FakeMachineControl) {
        let control = FakeMachineControl()
        let harness = Harness(control: control)
        var spec = VirtualMachineSpec(
            name: "alpine", cpuCount: 2, memorySize: 2 << 30,
            boot: .linuxKernel(LinuxKernelBoot(kernel: URL(filePath: "/Image"), commandLine: "")),
            display: DisplaySpec(width: 1024, height: 768))
        spec.id = VirtualMachineID()
        _ = try await harness.supervisor.start(spec)
        _ = try await harness.supervisor.checkIn(spec.id, worker: 7, control: control)
        try await harness.supervisor.report(.running, detail: nil, for: spec.id)
        return (harness, control)
    }

    @Test func returnsLiveGuestMetricsAndMarksProcessNamesAsGuestData() async throws {
        let setup = try await Self.runningHarness()
        let harness = setup.harness
        let control = setup.control

        control.guest.setMetrics(
            GuestMetrics(
                cpuPercent: 24.5,
                memoryTotalBytes: 16 << 30,
                memoryAvailableBytes: 4 << 30,
                diskTotalBytes: 128 << 30,
                diskFreeBytes: 64 << 30,
                processes: [
                    GuestProcessMetric(pid: 42, name: "swift-build", memoryBytes: 512 << 20, cpuPercent: 12.25),
                    GuestProcessMetric(pid: 77, name: "idle-helper", memoryBytes: 10 << 20, cpuPercent: nil),
                ]))

        let result = try await harness.callTool("vm_metrics", ["vm": "alpine"])
        let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains("CPU: 24.5%"))
        #expect(text.contains("64.0 GiB used / 128.0 GiB total (64.0 GiB free)"))
        #expect(text.contains("PID 42"))
        #expect(text.contains("swift-build"))
        #expect(text.contains("12.2% CPU") || text.contains("12.3% CPU"))

        let metrics = try #require(result["structuredContent"]?["metrics"])
        #expect(metrics["cpuPercent"] == 24.5)
        #expect(metrics["memoryTotalBytes"] == .number(Double(16 << 30)))
        #expect(metrics["memoryAvailableBytes"] == .number(Double(4 << 30)))
        #expect(metrics["diskTotalBytes"] == .number(Double(128 << 30)))
        #expect(metrics["diskFreeBytes"] == .number(Double(64 << 30)))
        let processes = try #require(metrics["processes"]?.arrayValue)
        #expect(processes.count == 2)
        #expect(processes[0]["pid"] == 42)
        #expect(processes[0]["name"]?["guestData"] == "swift-build")
        #expect(processes[1]["cpuPercent"] == nil)
    }

    @Test func handlesUnavailableCpuAndPropagatesGuestFailures() async throws {
        let setup = try await Self.runningHarness()
        let harness = setup.harness
        let control = setup.control

        control.guest.setMetrics(
            GuestMetrics(
                cpuPercent: nil,
                memoryTotalBytes: 4 << 30,
                memoryAvailableBytes: 2 << 30,
                diskTotalBytes: 32 << 30,
                diskFreeBytes: 16 << 30,
                processes: []))

        let result = try await harness.callTool("vm_metrics", ["vm": "alpine"])
        let text = result["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(text.contains("CPU: unavailable"))

        control.guest.failMetrics(with: .guestFeatureUnavailable("metrics/read is not supported on this guest."))
        let failed = try await harness.callTool("vm_metrics", ["vm": "alpine"])
        #expect(failed["isError"] == true)
        #expect(failed["structuredContent"]?["error"]?["kind"] == "failed")
    }
}
