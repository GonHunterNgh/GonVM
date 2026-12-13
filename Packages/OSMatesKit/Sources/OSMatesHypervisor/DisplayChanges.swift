// A virtio GPU's display event and the changes it announces, for both of the engine's GPUs (VIRTIO 1.3, 5.7.4;
// ADR-0044). One event announces every scanout's new size and every port's connection. A size is acknowledged once the
// driver read the event after the change, cleared it, and had GET_DISPLAY_INFO answer with the size; the clear and the
// answer come in either order, as the specification orders neither. Linux before 7.2 clears right after it rings for
// the answer, and from 7.2 on once the answer came and it sent its hotplug event; viogpudo clears after the answer or,
// from virtio-win/kvm-guest-drivers-windows#1735 on, before it asks. A clear leaves the event set while a change came
// after the driver's read, and notifies again, so that the driver's next pass reads it. Guarded by the device's
// `deviceLock`.
struct DisplayChanges {
    // VIRTIO_GPU_EVENT_DISPLAY.
    static let displayEvent: UInt32 = 1

    // What became of a new preferred size.
    enum State: Equatable, Sendable {
        // The driver was told, and has yet to read the event, clear it and have GET_DISPLAY_INFO answer with the size.
        case announced
        case acknowledged
        // The driver takes the size when it starts next.
        case pending(String)
        case failed(String)
    }

    private struct Change {
        var number: Int
        var state: State
        // The driver read the event since the change.
        var isRead = false
        var isCleared = false
        var isServed = false
    }

    // events_read.
    private(set) var events: UInt32 = 0
    private var changes: [Change?]
    private var count = 0
    // A change of connections came after the driver last read the event.
    private var hasUnreadConnections = false
    // The driver has yet to read the event since it was last notified.
    private var isNotified = false
    // The driver read the event since it last cleared it.
    private var isReadSinceClear = false

    init(scanouts: Int) {
        changes = Array(repeating: nil, count: scanouts)
    }

    var isEventSet: Bool { events & Self.displayEvent != 0 }

    // A scanout's new preferred size. One GET_DISPLAY_INFO last answered with stands acknowledged while no event is
    // set; any other sets the event, for the GPU to notify of, and is announced when the driver is ready and takes
    // configuration changes.
    mutating func change(scanout index: Int, isServed: Bool, isDriverReady: Bool, takesChanges: Bool)
        -> (number: Int, state: State)
    {
        count += 1
        if isServed, !isEventSet {
            changes[index] = Change(number: count, state: .acknowledged, isRead: true, isCleared: true, isServed: true)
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
        isNotified = isNotified || state == .announced
        changes[index] = Change(number: count, state: state)
        return (count, state)
    }

    mutating func refuse(_ reason: String) -> (number: Int, state: State) {
        count += 1
        return (count, .failed(reason))
    }

    // A change of connections sets the event; true when the GPU is to notify, which it need not while the driver has
    // yet to read the event since the last notification.
    mutating func raise(isDriverReady: Bool, takesChanges: Bool) -> Bool {
        events |= Self.displayEvent
        hasUnreadConnections = true
        guard !isNotified else { return false }
        isNotified = isDriverReady && takesChanges
        return true
    }

    // A read of events_read, at 0, with the event set shows the driver every change made so far.
    mutating func read(at offset: UInt64) {
        guard offset < 4, isEventSet else { return }
        isNotified = false
        isReadSinceClear = true
        hasUnreadConnections = false
        for index in changes.indices where changes[index]?.state == .announced {
            changes[index]?.isRead = true
        }
    }

    // Of the device configuration only events_clear, at 4, takes writes: a bit written 1 clears that event (5.7.4.1).
    // A clear counts for the changes the driver read; true when the GPU is to notify of one it has not.
    mutating func write(_ value: UInt64, at offset: UInt64) -> Bool {
        guard (4..<8).contains(offset) else { return false }
        let cleared = UInt32(truncatingIfNeeded: value << (8 * (offset - 4))) & events
        events &= ~cleared
        guard cleared & Self.displayEvent != 0 else { return false }
        let wasRead = isReadSinceClear
        isReadSinceClear = false
        for index in changes.indices where changes[index]?.state == .announced && changes[index]?.isRead == true {
            changes[index]?.isCleared = true
            settle(index)
        }
        let isUnread =
            hasUnreadConnections || changes.contains { $0?.state == .announced && $0?.isRead == false }
        guard isUnread else {
            isNotified = false
            return false
        }
        events |= Self.displayEvent
        // Once a read, so that a driver that clears without reading is not notified without end.
        guard wasRead else { return false }
        isNotified = true
        return true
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
        hasUnreadConnections = false
        isNotified = false
        isReadSinceClear = false
        for index in changes.indices where changes[index]?.state == .announced {
            changes[index]?.state = .pending("the driver reset the device")
        }
    }

    // A change the host waits on does not outlive its run.
    mutating func restore(events saved: UInt32) {
        events = saved
        hasUnreadConnections = false
        isNotified = false
        isReadSinceClear = false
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
