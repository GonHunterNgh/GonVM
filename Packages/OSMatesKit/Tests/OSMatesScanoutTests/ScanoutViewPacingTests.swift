import AppKit
import Foundation
import OSMatesDomain
import OSMatesGPU
import OSMatesTesting
import QuartzCore
import Testing

@testable import OSMatesScanout

@MainActor
@Suite(.timeLimit(.minutes(1))) struct ScanoutViewPacingTests {
    @Test func shouldPauseDisplayLinkWhenOccludedOrMiniaturized() {
        #expect(!ScanoutView.shouldPauseDisplayLink(isVisible: true, isMiniaturized: false))
        #expect(ScanoutView.shouldPauseDisplayLink(isVisible: false, isMiniaturized: false))
        #expect(ScanoutView.shouldPauseDisplayLink(isVisible: true, isMiniaturized: true))
        #expect(ScanoutView.shouldPauseDisplayLink(isVisible: false, isMiniaturized: true))
    }

    @Test func scanoutViewPausesDisplayLinkInHeadlessWindowAndAppliesProfile() {
        let source = FakeScanoutSource()
        let view = ScanoutView(source: source, refreshesItself: true)
        defer { view.stop() }
        #expect(view.isDisplayLinkPaused)
        #expect(view.performanceProfile == .standard)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled, .miniaturizable],
            backing: .buffered, defer: false)
        window.contentView?.addSubview(view)
        #expect(view.isDisplayLinkPaused, "an unshown window is occluded and must pause CADisplayLink")
        #expect(view.displayLinkFrameRateRange == .default)

        view.performanceProfile = .debugLight
        #expect(view.performanceProfile == .debugLight)
        #expect(view.displayLinkFrameRateRange?.minimum == 30)
        #expect(view.displayLinkFrameRateRange?.maximum == 30)
        #expect(view.displayLinkFrameRateRange?.preferred == 30)

        view.performanceProfile = .standard
        #expect(view.displayLinkFrameRateRange == .default)

        NotificationCenter.default.post(name: NSWindow.didMiniaturizeNotification, object: window)
        #expect(view.isDisplayLinkPaused)

        view.stop()
        #expect(view.isDisplayLinkPaused)
    }

    @Test func gpuLimitsForProfileMatchStandardAndDebugLight() {
        #expect(GPULimits.forProfile(.standard) == .standard)
        #expect(GPULimits.forProfile(.standard, windows: false) == .standard)
        #expect(GPULimits.forProfile(.standard, windows: true) == .windows)

        let linuxLight = GPULimits.forProfile(.debugLight, windows: false)
        #expect(linuxLight.resourceBytes == 512 << 20)
        #expect(linuxLight.mappedBytes == 512 << 20)
        #expect(linuxLight.serverContexts == 16)
        #expect(linuxLight.resources == GPULimits.standard.resources)
        #expect(linuxLight.contexts == GPULimits.standard.contexts)
        #expect(linuxLight.backingEntries == GPULimits.standard.backingEntries)
        #expect(linuxLight.requestBytes == GPULimits.standard.requestBytes)

        let windowsLight = GPULimits.forProfile(.debugLight, windows: true)
        #expect(windowsLight.resourceBytes == 512 << 20)
        #expect(windowsLight.mappedBytes == 512 << 20)
        #expect(windowsLight.serverContexts == 16)
        #expect(windowsLight.resources == GPULimits.windows.resources)
        #expect(windowsLight.contexts == GPULimits.windows.contexts)
        #expect(windowsLight.backingEntries == GPULimits.windows.backingEntries)
        #expect(windowsLight.requestBytes == GPULimits.windows.requestBytes)
    }
}
