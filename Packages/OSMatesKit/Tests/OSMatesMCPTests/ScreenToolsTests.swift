import CoreGraphics
import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesTesting
import Testing

@testable import OSMatesMCP

// Every tool's result carries what its text says as structured content, which `osmates agent --json` prints; the server
// leaves it out of a result with an image, for Codex (ADR-0036 point 3, ADR-0143).
@Suite(.timeLimit(.minutes(1))) struct ScreenToolsTests {
    let control: FakeMachineControl
    let harness: Harness
    let toolbox: VirtualMachineToolbox

    init() throws {
        control = FakeMachineControl(screenshot: try VirtualMachineToolboxTests.png(width: 1024, height: 768))
        let harness = Harness(control: control)
        self.harness = harness
        toolbox = VirtualMachineToolbox(
            service: harness.supervisor, jobs: harness.jobs, recognizer: FakeTextRecognizer(),
            openFile: { _ in throw CancellationError() }, openSource: { _ in throw CancellationError() })
    }

    func startMachine() async throws {
        var spec = VirtualMachineSpec(
            name: "alpine", cpuCount: 1, memorySize: 512 << 20,
            boot: .linuxKernel(LinuxKernelBoot(kernel: URL(filePath: "/Image"), commandLine: "")),
            display: DisplaySpec(width: 1024, height: 768))
        spec.id = VirtualMachineID()
        _ = try await harness.supervisor.start(spec)
        _ = try await harness.supervisor.checkIn(spec.id, worker: 7, control: control)
        try await harness.supervisor.report(.running, detail: nil, for: spec.id)
    }

    func call(_ tool: String, _ arguments: [String: JSONValue]) async throws -> MCPToolResult {
        guard case .result(let result) = await toolbox.call(tool, arguments: arguments, context: MCPCallContext())
        else { throw CancellationError() }
        ToolResultCheck.check(result, tool: tool)
        return result
    }

    func text(_ result: MCPToolResult) -> String {
        result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    @Test func theStructuredContentSaysWhatTheTextSays() async throws {
        try await startMachine()
        control.pointer = DisplayPoint(x: 40, y: 50)

        let shot = try await call("screen_capture", ["vm": "alpine", "max_long_edge": 512])
        let zoom = try await call("screen_capture", ["vm": "alpine", "region": [100, 100, 356, 228], "format": "png"])
        let actions = try await call(
            "input_actions",
            [
                "vm": "alpine",
                "actions": [
                    ["action": "mouse_move", "coordinate": [40, 50]], ["action": "cursor_position"],
                    ["action": "zoom", "region": [0, 0, 512, 384]],
                ],
            ])

        let fields = try #require(shot.structuredContent)
        #expect(text(shot).contains("frame_id 5e0c9b21-1") && fields["frameId"] == "5e0c9b21-1")
        #expect(text(shot).contains("512 x 384 pixels") && fields["width"] == 512 && fields["height"] == 384)
        #expect(text(shot).contains("display 1024 x 768") && fields["displayWidth"] == 1024)
        #expect(fields["displayHeight"] == 768 && fields["scale"] == 2 && fields["format"] == "jpeg")
        #expect(fields["region"] == nil)
        let zoomed = try #require(zoom.structuredContent)
        #expect(text(zoom).contains("(100, 100) to (356, 228)") && zoomed["region"] == [100, 100, 356, 228])
        #expect(zoomed["width"] == 256 && zoomed["scale"] == 1 && zoomed["format"] == "png")

        let performed = try #require(actions.structuredContent)
        #expect(text(actions).contains("Performed 3 action(s)") && performed["performed"] == 3)
        let verification = try #require(performed["verification"])
        #expect(text(actions).contains(verification["evidence"]?.stringValue ?? "none"))
        #expect(text(actions).contains("X=40, Y=50") && performed["cursor"] == ["x": 40, "y": 50])
        #expect(performed["screenshots"]?.arrayValue?.first?["region"] == [0, 0, 512, 384])
    }

    @Test func aWaitWithAScreenshotCarriesIt() async throws {
        try await startMachine()

        let result = try await call(
            "screen_wait", ["vm": "alpine", "until": "stable", "timeout_seconds": 1, "max_long_edge": 256])

        let fields = try #require(result.structuredContent)
        #expect(fields["satisfied"] == true && fields["frameId"] == "5e0c9b21-1")
        #expect(fields["screenshot"]?["width"] == 256 && fields["screenshot"]?["frameId"] == "5e0c9b21-1")
    }

    @Test func aStopSaysWhatItDid() async throws {
        try await startMachine()

        let stopped = try await call("vm_stop", ["vm": "alpine", "force": true])

        #expect(text(stopped).contains("Powered alpine off.") && stopped.structuredContent == ["outcome": "poweredOff"])
    }

    @Test func aShutdownSaysWhatItDid() async throws {
        try await startMachine()

        let asked = try await call("vm_stop", ["vm": "alpine"])

        #expect(
            text(asked).hasPrefix("Asked alpine to shut down.") && asked.structuredContent?["outcome"] == "shutdown")
    }

    // A failure after a step that made an image keeps its error over MCP, image or not (ADR-0130).
    @Test func aFailureWithAnImageKeepsItsError() async throws {
        try await startMachine()

        let failed = try await harness.callTool(
            "input_actions",
            ["vm": "alpine", "actions": [["action": "zoom", "region": [0, 0, 512, 384]], ["action": "left_click"]]])

        #expect(failed["content"]?.arrayValue?.contains { $0["type"] == "image" } == true)
        #expect(failed["isError"] == true)
        let error = try #require(failed["structuredContent"]?["error"])
        #expect(error["kind"] == "wrongInput" && error["message"]?.stringValue?.contains("pointer") == true)
    }

    @Test func anImageResultCarriesNoStructuredContent() async throws {
        try await startMachine()
        control.guest.copyInGuest(
            ClipboardContent(
                image: try ClipboardImage(png: try VirtualMachineToolboxTests.png(width: 64, height: 32).png)))

        let shot = try await harness.callTool("screen_capture", ["vm": "alpine"])
        let clipboard = try await harness.callTool("vm_read_clipboard", ["vm": "alpine"])
        let moved = try await harness.callTool(
            "input_actions", ["vm": "alpine", "actions": [["action": "mouse_move", "coordinate": [1, 2]]]])
        let waited = try await harness.callTool(
            "screen_wait", ["vm": "alpine", "until": "stable", "screenshot": false, "timeout_seconds": 1])

        for result in [shot, clipboard] {
            #expect(result["content"]?.arrayValue?.contains { $0["type"] == "image" } == true)
            #expect(result["structuredContent"] == nil)
        }
        #expect(moved["structuredContent"]?["performed"] == 1)
        #expect(waited["structuredContent"]?["satisfied"] == true)
        let read = try await call("vm_read_clipboard", ["vm": "alpine"])
        #expect(
            read.structuredContent?["image"]?["width"] == 64 && read.structuredContent?["image"]?["shownWidth"] == 64)
    }

    @Test func screenWaitIncludesChangedRegionWhenProvided() async throws {
        try await startMachine()
        let before = control.frame
        try await control.perform([.move(to: DisplayPoint(x: 10, y: 10))], by: .window, origin: .person, frame: nil)
        control.nextChangedRegion = DisplayRegion(x: 64, y: 128, width: 96, height: 64)

        let waited = try await harness.callTool(
            "screen_wait",
            [
                "vm": "alpine", "until": "changed", "since_frame": .string(before.description),
                "screenshot": false, "timeout_seconds": 1,
            ])

        #expect(waited["structuredContent"]?["satisfied"] == true)
        #expect(waited["structuredContent"]?["changedRegion"] == [64, 128, 160, 192])
        let contentText = waited["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(contentText.contains("Changed region: [64, 128, 160, 192]."), "\(contentText)")

        // With screenshot: true, MCP strips structuredContent, so changedRegion must still be visible in text.
        control.nextChangedRegion = DisplayRegion(x: 64, y: 128, width: 96, height: 64)
        let withImage = try await harness.callTool(
            "screen_wait",
            [
                "vm": "alpine", "until": "changed", "since_frame": .string(before.description),
                "screenshot": true, "timeout_seconds": 1, "max_long_edge": 512,
            ])
        let imageText = withImage["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(imageText.contains("Changed region: [64, 128, 160, 192]."), "\(imageText)")
        #expect(control.screenshotSizes.last == 512)
    }

    @Test func screenWaitSkipsScreenshotOnTimeout() async throws {
        try await startMachine()
        let beforeShots = control.screenshots

        let waited = try await call(
            "screen_wait", ["vm": "alpine", "until": "changed", "screenshot": true, "timeout_seconds": 0])

        #expect(waited.structuredContent?["satisfied"] == false)
        #expect(waited.structuredContent?["screenshot"] == nil)
        #expect(control.screenshots == beforeShots)
    }

    @Test func screenCaptureThreadsMaxPixelSizeAndSkipsDisplayStateWithoutRegion() async throws {
        try await startMachine()
        let full = try await call("screen_capture", ["vm": "alpine", "max_long_edge": 512])
        #expect(control.screenshotSizes.last == 512)
        #expect(full.structuredContent?["frameId"] == "5e0c9b21-1")
        #expect(full.structuredContent?["displayWidth"] == 1024 && full.structuredContent?["width"] == 512)

        _ = try await call("screen_capture", ["vm": "alpine", "region": [0, 0, 256, 256], "max_long_edge": 512])
        #expect(control.screenshotSizes.last == .some(nil))
    }

    @Test func inputActionsAndTypeTextRespectVerifyFalse() async throws {
        try await startMachine()
        let beforeWaits = control.displayWaits.count
        let moved = try await call(
            "input_actions",
            ["vm": "alpine", "actions": [["action": "key", "text": "Escape"]], "verify": false])
        #expect(moved.structuredContent?["performed"] == 1)
        #expect(moved.structuredContent?["verification"] == nil)
        #expect(control.displayWaits.count == beforeWaits)

        let beforeReads = control.displayStateReads
        let typed = try await call(
            "type_text", ["vm": "alpine", "text": "hi", "method": "keys", "verify": false])
        #expect(typed.structuredContent?["method"] == "keys")
        #expect(typed.structuredContent?["verification"] == nil)
        #expect(control.displayWaits.count == beforeWaits)
        #expect(control.displayStateReads == beforeReads)
    }

    @Test func encodesCGImageDirectlyWithOptionalRegionCrop() throws {
        let context = try #require(
            CGContext(
                data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())

        let full = try ScreenshotEncoding.encode(cgImage: image, maxLongEdge: 200, format: .jpeg)
        #expect(full.width == 200 && full.height == 100 && !full.data.isEmpty)

        let cropped = try ScreenshotEncoding.encode(
            cgImage: image, maxLongEdge: 400, format: .png,
            region: DisplayRegion(x: 50, y: 25, width: 120, height: 60))
        #expect(cropped.width == 120 && cropped.height == 60 && !cropped.data.isEmpty)
    }

    @Test func inputActionsChainsMultiStepMacroWithWaitScreenAndScreenshot() async throws {
        try await startMachine()
        control.nextChangedRegion = DisplayRegion(x: 10, y: 20, width: 100, height: 80)

        let result = try await call(
            "input_actions",
            [
                "vm": "alpine",
                "actions": [
                    ["action": "left_click", "coordinate": [50, 60]],
                    ["action": "wait_ms", "ms": 0],
                    ["action": "wait_screen", "until": "changed", "timeout_seconds": 1],
                    ["action": "paste", "text": "xin chao", "press_enter": true],
                    ["action": "wait_screen", "until": "stable", "quiet_ms": 50, "timeout_seconds": 1],
                    ["action": "key", "text": "Escape"],
                ],
                "screenshot": true,
                "max_long_edge": 512,
            ])

        #expect(
            control.performed == [
                .click(at: DisplayPoint(x: 50, y: 60), button: .left, count: 1, modifiers: []),
                .paste("xin chao"),
                .press(Keystroke(.return)),
                .press(Keystroke(.escape)),
            ])
        let fields = try #require(result.structuredContent)
        #expect(fields["performed"] == 6)
        #expect(fields["changedRegion"] == [10, 20, 110, 100])
        #expect(fields["screenshots"]?.arrayValue?.first?["width"] == 512)
        #expect(text(result).contains("Changed region: [10, 20, 110, 100]."), "\(text(result))")
        #expect(text(result).contains("512 x 384 pixels"), "\(text(result))")

        // Over MCP wire, structuredContent is stripped beside an image so changedRegion must remain in text.
        control.nextChangedRegion = DisplayRegion(x: 4, y: 8, width: 40, height: 32)
        let wire = try await harness.callTool(
            "input_actions",
            [
                "vm": "alpine",
                "actions": [["action": "left_click", "coordinate": [12, 16]]],
                "screenshot": true,
                "max_long_edge": 512,
            ])
        #expect(wire["content"]?.arrayValue?.contains { $0["type"] == "image" } == true)
        #expect(wire["structuredContent"] == nil)
        let wireText = wire["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(wireText.contains("Changed region: [4, 8, 44, 40]."), "\(wireText)")
    }

    @Test func inputActionsWaitScreenSkipsRedundantVerifyWaitAndValidatesArguments() async throws {
        try await startMachine()
        let waitsBefore = control.displayWaits.count
        control.nextChangedRegion = DisplayRegion(x: 1, y: 2, width: 30, height: 40)

        let result = try await call(
            "input_actions",
            [
                "vm": "alpine",
                "actions": [
                    ["action": "left_click", "coordinate": [20, 30]],
                    ["action": "wait_screen", "until": "changed", "timeout_seconds": 1],
                ],
            ])

        #expect(control.displayWaits.count - waitsBefore == 1)
        let fields = try #require(result.structuredContent)
        #expect(fields["verification"]?["status"] == "verified")
        #expect(fields["changedRegion"] == [1, 2, 31, 42])

        let performedBefore = control.performed.count
        let badWaitMs = try await call(
            "input_actions",
            ["vm": "alpine", "actions": [["action": "key", "text": "a"], ["action": "wait_ms", "ms": -5]]])
        let badWaitMsFloat = try await call(
            "input_actions",
            ["vm": "alpine", "actions": [["action": "key", "text": "a"], ["action": "wait_ms", "ms": 1.5]]])
        let badWaitScreen = try await call(
            "input_actions",
            [
                "vm": "alpine",
                "actions": [["action": "key", "text": "a"], ["action": "wait_screen", "until": "never"]],
            ])
        let badWaitTimeoutFloat = try await call(
            "input_actions",
            [
                "vm": "alpine",
                "actions": [["action": "key", "text": "a"], ["action": "wait_screen", "timeout_seconds": -0.5]],
            ])
        let badWaitQuietFloat = try await call(
            "input_actions",
            [
                "vm": "alpine",
                "actions": [
                    ["action": "key", "text": "a"],
                    ["action": "wait_screen", "until": "stable", "quiet_ms": 49.5],
                ],
            ])
        let badPaste = try await call(
            "input_actions",
            ["vm": "alpine", "actions": [["action": "key", "text": "a"], ["action": "paste", "text": "a\0b"]]])
        for bad in [badWaitMs, badWaitMsFloat, badWaitScreen, badWaitTimeoutFloat, badWaitQuietFloat, badPaste] {
            #expect(bad.isError)
            #expect(text(bad).contains("Nothing was performed."), "\(text(bad))")
        }
        #expect(control.performed.count == performedBefore)
    }

    @Test func inputActionsDropsCrossDisplayChangedRegionAndReportsWaitScreenTimeout() async throws {
        try await startWindows(displays: 2)
        control.nextChangedRegion = DisplayRegion(x: 5, y: 6, width: 20, height: 30)

        let crossDisplay = try await call(
            "input_actions",
            [
                "vm": "win",
                "display": 0,
                "verify": false,
                "actions": [
                    ["action": "left_click", "display": 1, "coordinate": [10, 10]],
                    ["action": "wait_screen", "display": 1, "until": "changed", "timeout_seconds": 1],
                ],
            ])
        #expect(crossDisplay.structuredContent?["changedRegion"] == nil)
        #expect(!text(crossDisplay).contains("Changed region:"), "\(text(crossDisplay))")

        let timedOut = try await call(
            "input_actions",
            [
                "vm": "win",
                "actions": [["action": "wait_screen", "until": "changed", "timeout_seconds": 0]],
            ])
        #expect(!timedOut.isError)
        let timeouts = try #require(timedOut.structuredContent?["waitTimeouts"]?.arrayValue)
        #expect(timeouts.count == 1)
        #expect(text(timedOut).contains("Action 1 wait_screen timed out:"), "\(text(timedOut))")

        // When screenshot: true strips structuredContent on the MCP wire, timeout details stay in text.
        let wireTimeout = try await harness.callTool(
            "input_actions",
            [
                "vm": "win",
                "actions": [["action": "wait_screen", "until": "changed", "timeout_seconds": 0]],
                "screenshot": true,
                "max_long_edge": 512,
            ])
        #expect(wireTimeout["structuredContent"] == nil)
        let wireText = wireTimeout["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(wireText.contains("Action 1 wait_screen timed out:"), "\(wireText)")
    }

    @Test func screenshotEncodingPassesThroughMatchingFormatAndDownscalesFast() throws {
        let shot = try VirtualMachineToolboxTests.png(width: 1024, height: 768)

        let pngPass = try ScreenshotEncoding.encode(shot, maxLongEdge: 1280, format: .png)
        #expect(pngPass.width == 1024 && pngPass.height == 768)
        #expect(pngPass.data == shot.png)

        let jpegScaled = try ScreenshotEncoding.encode(shot, maxLongEdge: 512, format: .jpeg)
        #expect(jpegScaled.width == 512 && jpegScaled.height == 384 && !jpegScaled.data.isEmpty)

        let jpegShot = Screenshot(png: jpegScaled.data, width: 1024, height: 768)
        let jpegPass = try ScreenshotEncoding.encode(jpegShot, maxLongEdge: 1280, format: .jpeg)
        #expect(jpegPass.width == 512 && jpegPass.height == 384)
        #expect(jpegPass.data == jpegScaled.data)

        let pngScaled = try ScreenshotEncoding.encode(shot, maxLongEdge: 512, format: .png)
        #expect(pngScaled.width == 512 && pngScaled.height == 384 && !pngScaled.data.isEmpty)

        #expect(throws: ScreenshotEncoding.EncodingError.unreadable) {
            _ = try ScreenshotEncoding.encode(
                Screenshot(png: Data([1, 2, 3]), width: 10, height: 10), maxLongEdge: 512, format: .jpeg)
        }
    }
}
