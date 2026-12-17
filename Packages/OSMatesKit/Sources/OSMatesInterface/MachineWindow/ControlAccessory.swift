import AppKit
import OSMatesDomain
import OSMatesPresentation

// Under the toolbar while an agent has the machine's lease: who, whether the session is recorded, and what the person
// can do, in the system's text and buttons (ADR-0077 point 12). The sentence wraps rather than truncates, and below
// about 720 points End Agent Session and Undo Agent Session… leave the row to the Machine menu; in the
// narrowest windows Recorded keeps only its symbol and Take Control or Resume Agent leaves for the Machine menu too.
// The row is as tall as its lines, which AppKit's standard height would cut; fullScreenMinHeight keeps it in full
// screen.
@MainActor
public final class ControlAccessory: NSTitlebarAccessoryViewController {
    private let row = NSStackView()
    private let symbol = NSImageView()
    private let headline = NSTextField(wrappingLabelWithString: "")
    private let recorded = NSStackView()
    private let recordedSymbol = NSImageView()
    private let recordedLabel = NSTextField(labelWithString: MachineWindowWords.recorded)
    private let take = NSButton()
    private let keep = NSButton()
    private let resume = NSButton()
    private let end = NSButton()
    private let undo = NSButton()
    // The buttons the lease offers, in their order; the row shows what fits.
    private var offered: [NSButton] = []
    public private(set) var state: ControlState?
    public var showsInFullScreen: Bool = true {
        didSet {
            guard showsInFullScreen != oldValue else { return }
            fullScreenMinHeight = showsInFullScreen ? max(Self.height, view.frame.height) : 0
            view.needsLayout = true
        }
    }
    public var autoResumeRemainingSeconds: Int? {
        didSet {
            updateResumeTitle()
        }
    }

    // One line beside default-size buttons, the height AppKit gives a bottom accessory.
    private static let height: CGFloat = 36

    // The least the sentence keeps beside the Machine menu's commands, about two lines' worth of the paused lease's.
    private static let sentenceWidth: CGFloat = 200
    // The least it keeps beside Take Control or Resume Agent and the word Recorded.
    private static let leastSentenceWidth: CGFloat = 100

    public init(target: AnyObject) {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .bottom
        automaticallyAdjustsSize = false
        headline.maximumNumberOfLines = 0
        headline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let buttons: [(NSButton, MachineAction, Selector, String)] = [
            (take, .takeControl, #selector(MachineWindowActions.takeControl(_:)), "control.take"),
            (resume, .resumeAgent, #selector(MachineWindowActions.resumeAgent(_:)), "control.resume"),
            (end, .endAgentSession, #selector(MachineWindowActions.endAgentSession(_:)), "control.end"),
            (undo, .undoAgentSession, #selector(MachineWindowActions.undoAgentSession(_:)), "control.undo"),
        ]
        for (button, action, selector, identifier) in buttons {
            button.title = action.title
            button.bezelStyle = .push
            button.toolTip = action.help
            button.target = target
            button.action = selector
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.setAccessibilityIdentifier(identifier)
        }
        keep.title = MachineWindowWords.keepControl
        keep.bezelStyle = .push
        keep.toolTip = MachineWindowWords.keepControlHelp
        keep.target = target
        keep.action = #selector(MachineWindowActions.keepControl(_:))
        keep.setContentCompressionResistancePriority(.required, for: .horizontal)
        keep.setAccessibilityIdentifier("control.keep")
        keep.isHidden = true
        recordedSymbol.image = NSImage(
            systemSymbolName: MachineStatus.Overlay.recorded.symbolName, accessibilityDescription: nil)
        recordedSymbol.setAccessibilityElement(false)
        recordedLabel.textColor = .secondaryLabelColor
        recorded.setViews([recordedSymbol, recordedLabel], in: .leading)
        recorded.orientation = .horizontal
        recorded.spacing = 4
        recorded.setContentCompressionResistancePriority(.required, for: .horizontal)
        recorded.setAccessibilityElement(true)
        recorded.setAccessibilityRole(.staticText)
        recorded.setAccessibilityLabel(MachineWindowWords.recordedHelp)
        recorded.toolTip = MachineWindowWords.recordedHelp
        recorded.setAccessibilityIdentifier("control.recorded")
        recorded.isHidden = true
        symbol.image = NSImage(
            systemSymbolName: MachineStatus.Overlay.agent(name: "", isPaused: false).symbolName,
            accessibilityDescription: nil)
        // The sentence says who drives; the symbol only marks it.
        symbol.setAccessibilityElement(false)
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        row.setViews([symbol, headline, recorded, space, take, keep, resume, end, undo], in: .leading)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        // The window's width is the person's; viewDidLayout fits the row into it.
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        row.frame = NSRect(x: 0, y: 0, width: 600, height: Self.height)
        row.setAccessibilityIdentifier("control.accessory")
        row.setAccessibilityElement(true)
        row.setAccessibilityRole(.group)
        row.toolTip = MachineWindowWords.controlSleep
        view = row
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    public func show(_ state: ControlState) {
        self.state = state
        headline.stringValue = MachineWindowWords.control(state)
        row.setAccessibilityLabel(headline.stringValue)
        row.setAccessibilityHelp(MachineWindowWords.controlSleep)
        recorded.isHidden = !state.recorded
        updateResumeTitle()
        view.needsLayout = true
    }

    private func updateResumeTitle() {
        guard let state else { return }
        let countingDown = state.isPaused && (autoResumeRemainingSeconds ?? 0) > 0
        if countingDown, let remaining = autoResumeRemainingSeconds {
            resume.title = "\(MachineAction.resumeAgent.title) (\(remaining)s)"
        } else {
            resume.title = MachineAction.resumeAgent.title
        }
        offered =
            state.isPaused
            ? (countingDown ? [keep, resume] : [resume]) + [end] + (state.canUndo ? [undo] : [])
            : [take]
        view.needsLayout = true
    }

    // The sentence takes the width the rest leaves; the Machine menu's commands go first when that is too little, then
    // the word Recorded, then the button the Machine menu also has.
    public override func viewDidLayout() {
        super.viewDidLayout()
        var shown = offered
        var word = !recorded.isHidden
        while sentenceWidth(beside: shown, word: word) < Self.sentenceWidth, let last = shown.last,
            last === undo || last === end
        {
            shown.removeLast()
        }
        if word, sentenceWidth(beside: shown, word: word) < Self.leastSentenceWidth {
            word = false
        }
        while sentenceWidth(beside: shown, word: word) < Self.leastSentenceWidth, !shown.isEmpty {
            shown.removeLast()
        }
        for button in [take, keep, resume, end, undo] {
            button.isHidden = !shown.contains(button)
        }
        recordedLabel.isHidden = !word
        let width = max(40, sentenceWidth(beside: shown, word: word).rounded(.down))
        if abs(headline.preferredMaxLayoutWidth - width) >= 1 {
            headline.preferredMaxLayoutWidth = width
            row.needsLayout = true
        }
        let height = max(Self.height, row.fittingSize.height.rounded(.up))
        if abs(row.frame.height - height) >= 1 {
            row.setFrameSize(NSSize(width: row.frame.width, height: height))
        }
        fullScreenMinHeight = showsInFullScreen ? height : 0
    }

    private func sentenceWidth(beside buttons: [NSButton], word: Bool) -> CGFloat {
        let others: [NSView] = [symbol] + buttons
        let marks: CGFloat =
            recorded.isHidden
            ? 0
            : row.spacing + recordedSymbol.fittingSize.width
                + (word ? recorded.spacing + recordedLabel.fittingSize.width : 0)
        // The others, the sentence and the space between the sentence and the buttons.
        let spacing = row.spacing * CGFloat(others.count + 1)
        return row.bounds.width - row.edgeInsets.left - row.edgeInsets.right - spacing - marks
            - others.reduce(0) { $0 + $1.fittingSize.width }
    }
}
