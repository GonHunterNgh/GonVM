// A virtio GPU's display event and the new preferred sizes it announces, for the engine's 2D GPU and its accelerated
// one alike (VIRTIO 1.3, 5.7.4; ADR-0044). One event announces the changes of every scanout. A change is acknowledged
// once the driver cleared the event and GET_DISPLAY_INFO answered with the size, in either order: the specification
// orders neither, Linux clears right after it rings for the read, and viogpudo clears after the answer or, from
// virtio-win/kvm-guest-drivers-windows#1735 on, before it asks. Guarded by the device's `deviceLock`.
struct DisplayChanges {
    // VIRTIO_GPU_EVENT_DISPLAY.
    static let displayEvent: UInt32 = 1

    // What became of a new preferred size.
    enum State: Equatable, Sendable {
        // The display event is set, and the driver was told.
        case announced
        case acknowledged
        // The driver takes the size when it starts next.
        case pending(String)
        case failed(String)
    }

    private struct Change {
        var number: Int
        var isServed: Bool
        var isCleared: Bool
        var state: State
    }

    // events_read.
    private(set) var events: UInt32 = 0
    private var changes: [Change?]
    private var count = 0

    init(scanouts: Int) {
        changes = Array(repeating: nil, count: scanouts)
    }

    var isEventSet: Bool { events & Self.displayEvent != 0 }

    // A scanout's new preferred size. One the driver read last stands acknowledged while no event is set; any other
    // sets the event, and is announced when the driver is ready and takes configuration changes.
    mutating func change(scanout index: Int, isRead: Bool, isDriverReady: Bool, takesChanges: Bool)
        -> (number: Int, state: State)
    {
        count += 1
        if isRead, !isEventSet {
            changes[index] = Change(number: count, isServed: true, isCleared: true, state: .acknowledged)
            return (count, .acknowledged)
        }
        events |= Self.displayEvent
        let state: State =
            if !isDriverReady {
                .pending("the display driver has not started")
            } else if !takesChanges {
                .pending("the display driver does not use MSI-X")
            } else {
                .announced
            }
        changes[index] = Change(number: count, isServed: false, isCleared: false, state: state)
        return (count, state)
    }

    mutating func refuse(_ reason: String) -> (number: Int, state: State) {
        count += 1
        return (count, .failed(reason))
    }

    // For a change of connections, which notifies once for a burst: true when the event was clear.
    mutating func raise() -> Bool {
        defer { events |= Self.displayEvent }
        return !isEventSet
    }

    // Of the device configuration only events_clear, at 4, takes writes: a bit written 1 clears that event (5.7.4.1).
    // A clear of an event that is not set counts for no change.
    mutating func write(_ value: UInt64, at offset: UInt64) {
        guard (4..<8).contains(offset) else { return }
        let cleared = UInt32(truncatingIfNeeded: value << (8 * (offset - 4))) & events
        events &= ~cleared
        guard cleared & Self.displayEvent != 0 else { return }
        for index in changes.indices where changes[index]?.state == .announced {
            changes[index]?.isCleared = true
            settle(index)
        }
    }

    // GET_DISPLAY_INFO answered with the scanout's size as of change `number`.
    mutating func served(scanout index: Int, through number: Int = .max) {
        guard let change = changes[index], change.state == .announced, change.number <= number else { return }
        changes[index]?.isServed = true
        settle(index)
    }

    // The event goes with the driver that did not take it, and so does an announced change.
    mutating func reset() {
        events = 0
        for index in changes.indices where changes[index]?.state == .announced {
            changes[index]?.state = .pending("the driver reset the device")
        }
    }

    // A change the host waits on does not outlive its run.
    mutating func restore(events saved: UInt32) {
        events = saved
        changes = changes.map { _ in nil }
    }

    // Nil once a later size of its scanout replaced it.
    func state(ofChange number: Int) -> State? {
        changes.lazy.compactMap(\.self).first { $0.number == number }?.state
    }

    private mutating func settle(_ index: Int) {
        guard let change = changes[index], change.isServed, change.isCleared else { return }
        changes[index]?.state = .acknowledged
    }
}
