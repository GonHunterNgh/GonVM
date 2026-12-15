import Foundation
import OSMatesPresentation
import Testing

@Suite(.serialized) struct AutoResumeTimerTests {
    let suite = "com.osmates.tests.auto-resume.\(UUID().uuidString)"

    @Test func preferenceDefaultsToDisabledAndPersistsPositiveSeconds() {
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let pref = AutoResumePreference(suite: suite)
        #expect(pref.seconds == 0)

        pref.seconds = 5
        #expect(AutoResumePreference(suite: suite).seconds == 5)

        pref.seconds = -3
        #expect(AutoResumePreference(suite: suite).seconds == 0)
    }

    @Test func autoResumeResetsOnActivityAndFiresAfterIdleDuration() {
        var timer = AutoResumeTimer(delaySeconds: 5)
        timer.paused(at: 100)
        #expect(timer.remainingSeconds(at: 103) == 2)
        #expect(!timer.shouldResume(at: 103))

        timer.activity(at: 103)
        #expect(timer.remainingSeconds(at: 106) == 2)
        #expect(!timer.shouldResume(at: 107.9))
        #expect(timer.shouldResume(at: 108.0))
    }

    @Test func keepControlCancelsAutoResumeUntilNextPause() {
        var timer = AutoResumeTimer(delaySeconds: 5)
        timer.paused(at: 100)
        timer.pinForPerson()
        #expect(timer.isPinnedForPerson)
        #expect(timer.remainingSeconds(at: 102) == nil)
        #expect(!timer.shouldResume(at: 200))

        timer.paused(at: 250)
        #expect(!timer.isPinnedForPerson)
        #expect(timer.shouldResume(at: 255))
    }

    @Test func disabledTimerNeverResumes() {
        var timer = AutoResumeTimer(delaySeconds: 0)
        timer.paused(at: 10)
        #expect(timer.remainingSeconds(at: 11) == nil)
        #expect(!timer.shouldResume(at: 1000))
    }
}
