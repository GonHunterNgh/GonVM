import AppKit

// Brief, auto-fading, non-activating HUD pill rendered over a machine window's display area.
// Completely pass-through to hit testing so it never steals focus or intercepts pointer events.
@MainActor
public final class HUDToastView: NSView {
    public static let defaultThrottleInterval: TimeInterval = 2.5
    public static let defaultDisplayDuration: TimeInterval = 2.0

    private let backdrop = NSVisualEffectView()
    private let stack = NSStackView()
    private let symbol = NSImageView()
    private let label = NSTextField(labelWithString: "")

    public var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    public private(set) var currentMessage: String?

    private var lastShownMessage: String?
    private var lastShownAt: TimeInterval?
    private var dismissTask: Task<Void, Never>?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        alphaValue = 0

        backdrop.material = .hudWindow
        backdrop.blendingMode = .withinWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 0.5
        backdrop.layer?.borderColor = NSColor.separatorColor.cgColor

        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        symbol.contentTintColor = .labelColor
        symbol.setContentHuggingPriority(.required, for: .horizontal)
        symbol.setContentCompressionResistancePriority(.required, for: .horizontal)

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        stack.setViews([symbol, label], in: .leading)
        stack.translatesAutoresizingMaskIntoConstraints = false

        backdrop.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            stack.topAnchor.constraint(equalTo: backdrop.topAnchor),
            stack.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
        ])

        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow?.shadowBlurRadius = 12
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func isAccessibilityElement() -> Bool {
        false
    }

    public override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        if newSuperview == nil {
            hide()
        }
    }

    public override func layout() {
        super.layout()
        backdrop.frame = bounds
        backdrop.layer?.cornerRadius = bounds.height / 2
    }

    public func preferredSize(maxWidth: CGFloat) -> NSSize {
        let fitting = stack.fittingSize
        let height = max(32, fitting.height.rounded(.up))
        let width = min(max(80, fitting.width.rounded(.up)), max(80, maxWidth))
        return NSSize(width: width, height: height)
    }

    // Shows `message` unless the identical message was shown within `throttle` seconds. Returns whether it displayed.
    @discardableResult
    public func show(
        _ message: String,
        symbolName: String? = nil,
        throttle: TimeInterval = defaultThrottleInterval,
        duration: TimeInterval = defaultDisplayDuration
    ) -> Bool {
        let timestamp = now()
        if throttle > 0, lastShownMessage == message, let lastShownAt, timestamp - lastShownAt < throttle {
            return false
        }
        lastShownMessage = message
        lastShownAt = timestamp
        currentMessage = message

        label.stringValue = message
        let image = symbolName.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        symbol.image = image
        symbol.isHidden = image == nil
        needsLayout = true
        superview?.needsLayout = true

        dismissTask?.cancel()
        isHidden = false
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                animator().alphaValue = 1
            }
        }

        if duration > 0 {
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard let self, !Task.isCancelled else { return }
                self.fadeOut()
            }
        }
        return true
    }

    public func hide(matching message: String? = nil) {
        if let message, currentMessage != message {
            return
        }
        dismissTask?.cancel()
        dismissTask = nil
        currentMessage = nil
        if message == nil || lastShownMessage == message {
            lastShownAt = nil
        }
        alphaValue = 0
        isHidden = true
    }

    private func fadeOut() {
        dismissTask = nil
        currentMessage = nil
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = 0
            isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup(
            { context in
                context.duration = 0.25
                animator().alphaValue = 0
            },
            completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.currentMessage == nil else { return }
                    self.isHidden = true
                }
            })
    }
}
