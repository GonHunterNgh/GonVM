import Testing

@testable import OSMatesHypervisor

// The display event and the changes it announces, as both of the engine's GPUs keep them (ADR-0044).
@Suite struct DisplayChangesTests {
    enum Step: Sendable {
        case answer
        case clear
    }

    // The GPU's part: a size change notifies, a connection change and a clear when told to.
    final class Device {
        var changes: DisplayChanges
        var notifications = 0

        init(scanouts: Int = 1) {
            changes = DisplayChanges(scanouts: scanouts)
        }

        func announce(scanout: Int = 0) -> Int {
            notifications += 1
            return changes.change(scanout: scanout, isServed: false, isDriverReady: true, takesChanges: true).number
        }

        func connect(isDriverReady: Bool = true, takesChanges: Bool = true) {
            if changes.raise(isDriverReady: isDriverReady, takesChanges: takesChanges) {
                notifications += 1
            }
        }

        func clear(at offset: UInt64 = 4) {
            if changes.write(1, at: offset) {
                notifications += 1
            }
        }

        func state(_ number: Int) -> DisplayChanges.State? {
            changes.state(ofChange: number)
        }
    }

    // VIRTIO 1.3 orders neither (5.7.4.2).
    @Test(arguments: [[Step.answer, .clear], [.clear, .answer]])
    func acknowledgesAnAnswerAndAClearInEitherOrder(_ steps: [Step]) {
        let device = Device()
        let number = device.announce()
        device.changes.read(at: 0)
        for step in steps {
            #expect(device.state(number) == .announced)
            switch step {
            case .answer: device.changes.served(scanout: 0)
            case .clear: device.clear()
            }
        }
        #expect(device.state(number) == .acknowledged && !device.changes.isEventSet)
        #expect(device.notifications == 1)
    }

    // The accelerated GPU's renderer answers with the sizes it took, which may be from before the change.
    @Test func anAnswerOfAnEarlierSizeIsNotTheChanges() {
        let device = Device()
        let first = device.announce()
        let second = device.announce()
        device.changes.read(at: 0)
        device.clear()

        device.changes.served(scanout: 0, through: first)
        #expect(device.state(second) == .announced)
        device.changes.served(scanout: 0, through: second)
        #expect(device.state(second) == .acknowledged)
    }

    // A change after the driver's read waits for its next pass, which the clear notifies of.
    @Test func aClearKeepsTheEventForAChangeMadeAfterTheRead() {
        let device = Device(scanouts: 2)
        let first = device.announce()
        device.changes.read(at: 0)
        device.changes.served(scanout: 0)
        let second = device.announce(scanout: 1)

        device.clear()
        #expect(device.notifications == 3, "notified again")
        #expect(device.state(first) == .acknowledged)
        #expect(device.changes.isEventSet && device.state(second) == .announced)
        device.changes.read(at: 0)
        device.changes.served(scanout: 1)
        device.clear()
        #expect(device.state(second) == .acknowledged && !device.changes.isEventSet)
        #expect(device.notifications == 3)
    }

    @Test func aClearKeepsTheEventForConnectionsChangedAfterTheRead() {
        let device = Device(scanouts: 2)
        device.connect()
        device.changes.read(at: 0)
        device.connect()
        #expect(device.notifications == 2, "the driver read the event")
        device.connect()
        #expect(device.notifications == 2, "it has yet to read again")

        device.clear()
        #expect(device.notifications == 3 && device.changes.isEventSet)
        device.changes.read(at: 0)
        device.clear()
        #expect(device.notifications == 3 && !device.changes.isEventSet)
    }

    // A driver that clears without reading keeps the event set and is notified once a read at most.
    @Test func aClearWithoutAReadOfTheEventCountsForNothing() {
        let device = Device()
        let number = device.announce()
        device.changes.served(scanout: 0)

        device.clear()
        device.clear()
        #expect(device.changes.isEventSet && device.state(number) == .announced)
        device.changes.read(at: 8)
        device.clear()
        #expect(device.changes.isEventSet, "num_scanouts is not the event")
        device.changes.read(at: 0)
        device.clear()
        #expect(device.state(number) == .acknowledged && !device.changes.isEventSet)
        #expect(device.notifications == 1)
    }

    // A driver that is not ready or takes no configuration change hears nothing, so the next change notifies.
    @Test func aNotificationNoDriverHeardHoldsNoneBack() {
        let device = Device()
        device.connect(isDriverReady: false)
        device.connect(takesChanges: false)
        device.connect()
        device.connect()
        #expect(device.notifications == 3)
        device.changes.reset()
        device.connect()
        #expect(device.notifications == 4, "the reset driver was told of nothing")
    }

    // A byte of events_clear clears its own bits; events_read takes no writes.
    @Test func clearsThroughEventsClearAlone() {
        let device = Device()
        let number = device.announce()
        device.changes.read(at: 0)
        device.changes.served(scanout: 0)

        device.clear(at: 0)
        device.clear(at: 5)
        #expect(device.changes.isEventSet && device.state(number) == .announced)
        device.clear()
        #expect(device.state(number) == .acknowledged)
    }
}
