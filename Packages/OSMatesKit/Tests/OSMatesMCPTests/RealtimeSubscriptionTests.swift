import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesExpectations
import OSMatesTesting
import Testing

@testable import OSMatesMCP

@Suite(.timeLimit(.minutes(1))) struct RealtimeSubscriptionTests {
    private static func runningHarness() async throws -> (
        harness: Harness, store: FakeMachineStore, control: FakeMachineControl, machineID: VirtualMachineID
    ) {
        let store = FakeMachineStore()
        let control = FakeMachineControl(screenshot: try VirtualMachineToolboxTests.png(width: 1024, height: 768))
        let harness = Harness(control: control, store: store)
        var spec = VirtualMachineSpec(
            name: "alpine", cpuCount: 1, memorySize: 512 << 20,
            boot: .linuxKernel(LinuxKernelBoot(kernel: URL(filePath: "/Image"), commandLine: "")),
            display: DisplaySpec(width: 1024, height: 768))
        let id = VirtualMachineID()
        spec.id = id
        _ = try await harness.supervisor.start(spec)
        _ = try await harness.supervisor.checkIn(id, worker: 7, control: control)
        try await harness.supervisor.report(.running, detail: nil, for: id)
        return (harness, store, control, id)
    }

    @Test func subscribesToScreenResourceAndDebouncesRapidChanges() async throws {
        let setup = try await Self.runningHarness()
        let harness = setup.harness
        let control = setup.control

        try await harness.initializeLegacy()
        let sub = try await harness.request(2, "resources/subscribe", ["uri": "osmates://alpine/screen"])
        #expect(sub["error"] == nil && sub["result"] != nil)

        // Wait until the screen watcher records the baseline frame and enters waitForDisplay.
        try await eventually(timeout: .seconds(5), every: .milliseconds(5)) {
            !control.displayWaits.isEmpty
        }

        // Rapidly produce three frame changes within <50ms; 250ms debounce should coalesce them into one notice.
        for x in [1, 2, 3] {
            try await control.perform([.move(to: DisplayPoint(x: x, y: x))], by: .window, origin: .person, frame: nil)
        }

        try await eventually(timeout: .seconds(5), every: .milliseconds(10)) {
            await !harness.client.notifications("notifications/resources/updated").isEmpty
        }
        try await Task.sleep(for: .milliseconds(100))

        let notices = await harness.client.notifications("notifications/resources/updated")
        #expect(notices.count == 1)
        #expect(notices.first?["params"]?["uri"] == "osmates://alpine/screen")

        let unsub = try await harness.request(3, "resources/unsubscribe", ["uri": "osmates://alpine/screen"])
        #expect(unsub["error"] == nil)
    }

    @Test func vmLogsCursorReadsForwardAndLongPollsNewBytes() async throws {
        let setup = try await Self.runningHarness()
        let harness = setup.harness
        let store = setup.store
        let id = setup.machineID

        store.appendConsole("hello\n", of: id)

        let first = try await harness.callTool("vm_logs", ["vm": "alpine", "source": "console", "offset": 0])
        #expect(first["structuredContent"]?["offset"] == 0)
        #expect(first["structuredContent"]?["nextOffset"] == 6)
        #expect(first["structuredContent"]?["text"]?["guestData"] == "hello\n")

        let polling = Task {
            try await harness.callTool(
                "vm_logs", ["vm": "alpine", "source": "console", "offset": 6, "wait_seconds": 2])
        }
        try await Task.sleep(for: .milliseconds(120))
        store.appendConsole("world\n", of: id)

        let polled = try await polling.value
        #expect(polled["structuredContent"]?["offset"] == 6)
        #expect(polled["structuredContent"]?["nextOffset"] == 12)
        #expect(polled["structuredContent"]?["text"]?["guestData"] == "world\n")

        let idle = try await harness.callTool(
            "vm_logs", ["vm": "alpine", "source": "console", "offset": 12, "wait_seconds": 0])
        #expect(idle["structuredContent"]?["offset"] == 12)
        #expect(idle["structuredContent"]?["nextOffset"] == 12)
        #expect(idle["structuredContent"]?["text"]?["guestData"] == "")

        // Omitting `offset` preserves tail-reading behavior without cursor fields.
        let tail = try await harness.callTool("vm_logs", ["vm": "alpine", "source": "console"])
        #expect(tail["structuredContent"]?["offset"] == nil)
        #expect(tail["structuredContent"]?["nextOffset"] == nil)
        #expect(tail["structuredContent"]?["text"]?["guestData"] == "hello\nworld\n")
    }

    @Test func emitsLogNotificationsHonoringLoggingSetLevel() async throws {
        let harness = Harness()
        let discover = try #require(try await harness.modern(1, "server/discover")["result"])
        #expect(discover["capabilities"]?["logging"] != nil)

        try await harness.initializeLegacy()

        // No level set yet -> suppressed.
        await harness.server.emitLogNotification(level: .error, logger: "vm", data: ["msg": "ignored"])
        try await Task.sleep(for: .milliseconds(20))
        #expect(await harness.client.notifications("notifications/message").isEmpty)

        let setLevel = try await harness.request(2, "logging/setLevel", ["level": "warning"])
        #expect(setLevel["result"] != nil && setLevel["error"] == nil)

        await harness.server.emitLogNotification(level: .info, logger: "vm", data: ["msg": "below threshold"])
        await harness.server.emitLogNotification(level: .warning, logger: "vm", data: ["msg": "at threshold"])
        await harness.server.emitLogNotification(level: .error, logger: "guest", data: "above threshold")

        try await eventually(timeout: .seconds(5), every: .milliseconds(5)) {
            await harness.client.notifications("notifications/message").count == 2
        }

        let messages = await harness.client.notifications("notifications/message")
        #expect(messages[0]["params"]?["level"] == "warning")
        #expect(messages[0]["params"]?["logger"] == "vm")
        #expect(messages[0]["params"]?["data"]?["msg"] == "at threshold")
        #expect(messages[1]["params"]?["level"] == "error")
        #expect(messages[1]["params"]?["logger"] == "guest")
        #expect(messages[1]["params"]?["data"] == "above threshold")
    }
}
