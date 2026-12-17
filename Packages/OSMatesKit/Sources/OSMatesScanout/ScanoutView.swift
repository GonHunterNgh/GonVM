import AppKit
import OSMatesDomain
import QuartzCore

// The Metal layer a scanout is drawn on, at the window's pixels. One that refreshes itself presents at each refresh of
// the screen it is on; any other's owner ticks the presenter at its own pace. Events pass through it to the view
// beneath, which takes the person's pointer.
@MainActor
public final class ScanoutView: NSView {
    public let presenter: ScanoutPresenter
    public let metalLayer: CAMetalLayer
    private let refreshesItself: Bool
    private var link: CADisplayLink?
    private var windowObservers: [any NSObjectProtocol] = []

    public var performanceProfile: PerformanceProfile = .standard {
        didSet {
            guard performanceProfile != oldValue else { return }
            applyFrameRateRange()
        }
    }

    public var isDisplayLinkPaused: Bool {
        link?.isPaused ?? true
    }

    var displayLinkFrameRateRange: CAFrameRateRange? {
        link?.preferredFrameRateRange
    }

    public static func shouldPauseDisplayLink(isVisible: Bool, isMiniaturized: Bool) -> Bool {
        !isVisible || isMiniaturized
    }

    public init(
        source: any ScanoutSource, refreshesItself: Bool = true, performanceProfile: PerformanceProfile = .standard
    ) {
        metalLayer = CAMetalLayer.scanout(on: source.metalDevice)
        presenter = ScanoutPresenter(source: source, layer: metalLayer)
        self.refreshesItself = refreshesItself
        self.performanceProfile = performanceProfile
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        presenter.isVisible = { [weak self] in
            self?.window.map {
                !Self.shouldPauseDisplayLink(
                    isVisible: $0.occlusionState.contains(.visible), isMiniaturized: $0.isMiniaturized)
            } ?? false
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    isolated deinit {
        stop()
    }

    public override func makeBackingLayer() -> CALayer {
        metalLayer
    }

    public override var isOpaque: Bool { true }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        sizeDrawable()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        sizeDrawable()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        clearWindowObservers()
        sizeDrawable()
        guard refreshesItself, let window else { return }
        let link = displayLink(target: presenter, selector: #selector(ScanoutPresenter.step(_:)))
        self.link = link
        applyFrameRateRange()
        updateDisplayLinkPauseState(for: window)
        link.add(to: .main, forMode: .common)
        observeWindowState(window)
    }

    private func applyFrameRateRange() {
        switch performanceProfile {
        case .standard:
            link?.preferredFrameRateRange = .default
        case .debugLight:
            let rate = Float(performanceProfile.preferredFrameRate)
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        }
    }

    private func observeWindowState(_ window: NSWindow) {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        windowObservers = names.map { name in
            center.addObserver(forName: name, object: window, queue: nil) { [weak self] notification in
                let forcePaused = notification.name == NSWindow.didMiniaturizeNotification
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.updateDisplayLinkPauseState(forcePaused: forcePaused) }
                } else {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.updateDisplayLinkPauseState(forcePaused: forcePaused) }
                    }
                }
            }
        }
    }

    private func clearWindowObservers() {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
    }

    private func updateDisplayLinkPauseState(for window: NSWindow? = nil, forcePaused: Bool = false) {
        guard let activeWindow = window ?? self.window else {
            link?.isPaused = true
            return
        }
        let isVisible = activeWindow.occlusionState.contains(.visible)
        let isMiniaturized = forcePaused || activeWindow.isMiniaturized
        link?.isPaused = Self.shouldPauseDisplayLink(isVisible: isVisible, isMiniaturized: isMiniaturized)
    }

    private func sizeDrawable() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = ScanoutLayout.drawableSize(of: bounds.size, scale: scale)
    }

    public func stop() {
        link?.invalidate()
        link = nil
        clearWindowObservers()
    }
}
