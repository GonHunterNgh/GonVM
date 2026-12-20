import Foundation
import OSMatesApplication
import OSMatesDomain
import OSMatesPresentation
import Testing

// What the machine window's title bar follows: the capture's cue, the full-screen toolbar preference and the agent's
// pointer under Reduce Motion (ADR-0048, ADR-0085).
@Suite struct CaptureCueTests {
    func captured(attended: Bool = true) -> CaptureState {
        var state = CaptureState(attended: attended)
        _ = state.machineChanged(takesInput: true)
        _ = state.keyChanged(windowIsKey: true)
        _ = state.focusChanged(displayHasFocus: true)
        return state
    }

    @Test func aHeldKeyboardSaysHowToReleaseIt() {
        #expect(captured().cue == .keyboard)
    }

    @Test func aHeldPointerSaysHowToReleaseItAndTheKeyboard() {
        var state = captured()
        _ = state.personCapturesPointer()
        #expect(state.cue == .pointer)
        _ = state.personReleasesPointer()
        #expect(state.cue == .keyboard)
    }

    @Test func aReleasedWindowThePersonCameToSaysNothing() {
        var state = captured()
        _ = state.personReleases()
        #expect(state.cue == nil)
    }

    @Test func aWindowThePersonHasNotComeToSaysClickToType() {
        let state = CaptureState(attended: false)
        #expect(state.cue == .clickToType)
    }

    // The agent's lease has the subtitle then; the person's keys reach nothing (ADR-0085).
    @Test func nothingWhileAnAgentDrives() {
        var state = captured()
        _ = state.watchingBegan()
        #expect(state.cue == nil)
        _ = state.watchingEnded()
        #expect(state.cue == .keyboard)
    }

    @Test func aPausedMachineTakesNoKeysSoSaysNothing() {
        var state = captured()
        _ = state.machineChanged(takesInput: false)
        #expect(state.cue == nil)
    }
}

@Suite(.serialized) struct FullScreenToolbarPreferenceTests {
    let suite = "com.osmates.tests.full-screen-toolbar.\(UUID().uuidString)"

    @Test func defaultsToPureFullScreenUntilThePersonTurnsToolbarOn() {
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let preference = FullScreenToolbarPreference(suite: suite)
        #expect(!preference.isOn)

        preference.isOn = true

        #expect(FullScreenToolbarPreference(suite: suite).isOn)
        preference.isOn.toggle()
        #expect(!FullScreenToolbarPreference(suite: suite).isOn)
    }

    @Test func fullScreenBannerDefaultsToHiddenAndPersists() {
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let preference = FullScreenBannerPreference(suite: suite)
        #expect(!preference.isOn)

        preference.isOn = true
        #expect(FullScreenBannerPreference(suite: suite).isOn)
    }
}

@Suite struct AgentPointerReduceMotionTests {
    @Test func aDragStepsAtOnceWithReduceMotion() {
        #expect(AgentPointerMotion.dragSegment(reduceMotion: true) == .zero)
        #expect(AgentPointerMotion.dragSegment(reduceMotion: false) == AgentPointerMotion.dragSegment)
    }
}

@Suite struct WorkerActivityTierTests {
    @Test func holdsLatencyCriticalWhenVisibleOrAgentDrivesAndDropsWhenIdleHidden() {
        let visibleIdle = WorkerActivityTier.tier(hasVisibleWindow: true, agentIsDriving: false)
        #expect(visibleIdle == .interactive)
        #expect(visibleIdle.options.contains(.latencyCritical))
        #expect(visibleIdle.options.contains(.userInitiatedAllowingIdleSystemSleep))

        let hiddenDriving = WorkerActivityTier.tier(hasVisibleWindow: false, agentIsDriving: true)
        #expect(hiddenDriving == .interactive)
        #expect(hiddenDriving.options.contains(.latencyCritical))

        let hiddenBooting = WorkerActivityTier.tier(hasVisibleWindow: false, agentIsDriving: false, isBooting: true)
        #expect(hiddenBooting == .interactive)
        #expect(!hiddenBooting.isBackgroundIdle)
        #expect(hiddenBooting.options.contains(.latencyCritical))
        #expect(WorkerActivityTier.bootGraceDuration == .seconds(60))

        let hiddenStopping = WorkerActivityTier.tier(
            hasVisibleWindow: false, agentIsDriving: false, isBooting: false, isStopping: true)
        #expect(hiddenStopping == .interactive)
        #expect(!hiddenStopping.isBackgroundIdle)
        #expect(hiddenStopping.options.contains(.latencyCritical))

        let hiddenIdle = WorkerActivityTier.tier(hasVisibleWindow: false, agentIsDriving: false, isBooting: false)
        #expect(hiddenIdle == .backgroundIdle)
        #expect(hiddenIdle.isBackgroundIdle)
        #expect(!visibleIdle.isBackgroundIdle)
        #expect(!hiddenDriving.isBackgroundIdle)
        #expect(!hiddenIdle.options.contains(.latencyCritical))
        #expect(hiddenIdle.options.contains(.userInitiatedAllowingIdleSystemSleep))
        #expect(
            WorkerActivityTier.activityTierDidChangeNotification
                == Notification.Name("com.osmates.worker.activityTierDidChange"))
    }
}
