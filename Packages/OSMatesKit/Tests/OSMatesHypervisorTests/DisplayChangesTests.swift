import Testing

@testable import OSMatesHypervisor

// The display event and the changes it announces, as both of the engine's GPUs keep them (ADR-0044).
@Suite struct DisplayChangesTests {
    enum Step: Sendable {
        case read
        case clear
    }

    func announced(_ changes: inout DisplayChanges) -> Int {
        changes.change(scanout: 0, isRead: false, isDriverReady: true, takesChanges: true).number
    }

    // VIRTIO 1.3 orders neither (5.7.4.2).
    @Test(arguments: [[Step.read, .clear], [.clear, .read]])
    func acknowledgesAReadAndAClearInEitherOrder(_ steps: [Step]) {
        var changes = DisplayChanges(scanouts: 1)
        let number = announced(&changes)
        for step in steps {
            #expect(changes.state(ofChange: number) == .announced)
            switch step {
            case .read: changes.served(scanout: 0)
            case .clear: changes.write(1, at: 4)
            }
        }
        #expect(changes.state(ofChange: number) == .acknowledged && !changes.isEventSet)
    }

    // The accelerated GPU's renderer answers with the sizes it took, which may be from before the change.
    @Test func aReadOfAnEarlierSizeIsNotTheChangesRead() {
        var changes = DisplayChanges(scanouts: 1)
        let first = announced(&changes)
        let second = announced(&changes)
        changes.write(1, at: 4)

        changes.served(scanout: 0, through: first)
        #expect(changes.state(ofChange: second) == .announced)
        changes.served(scanout: 0, through: second)
        #expect(changes.state(ofChange: second) == .acknowledged)
    }

    // A byte of events_clear clears its own bits; events_read takes no writes.
    @Test func clearsThroughEventsClearAlone() {
        var changes = DisplayChanges(scanouts: 1)
        let number = announced(&changes)
        changes.served(scanout: 0)

        changes.write(1, at: 0)
        changes.write(1, at: 5)
        #expect(changes.isEventSet && changes.state(ofChange: number) == .announced)
        changes.write(1, at: 4)
        #expect(changes.state(ofChange: number) == .acknowledged)
    }
}
