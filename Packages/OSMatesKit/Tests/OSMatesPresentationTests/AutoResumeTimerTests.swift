import Foundation
import OSMatesDomain
import OSMatesPresentation
import Testing

@Suite(.serialized) struct AutoResumeTimerTests {
    let suite = "com.osmates.tests.auto-resume.\(UUID().uuidString)"

    @Test func preferenceDefaultsToDisabledAndPersistsPositiveSeconds() {
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        #expect(AutoResumePreference.defaultSuite == "com.osmates.OSMates")
        #expect(AutoResumePreference.choices == [0, 30, 60, 120])
        #expect(TakeoverPreference.defaultSuite == "com.osmates.OSMates")
        let pref = AutoResumePreference(suite: suite)
        #expect(pref.seconds == 0)

        pref.seconds = 5
        #expect(AutoResumePreference(suite: suite).seconds == 5)

        pref.seconds = -3
        #expect(AutoResumePreference(suite: suite).seconds == 0)
    }

    @Test func performanceProfilePreferenceUsesSharedSuiteAndDefaultsToStandard() {
        let profileSuite = "com.osmates.tests.performance-profile.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: profileSuite) }
        #expect(PerformanceProfilePreference.defaultSuite == "com.osmates.OSMates")
        #expect(PerformanceProfilePreference.key == "PerformanceProfile")

        let pref = PerformanceProfilePreference(suite: profileSuite)
        #expect(pref.profile == .standard)

        pref.profile = .debugLight
        #expect(UserDefaults(suiteName: profileSuite)?.string(forKey: "PerformanceProfile") == "debugLight")
        #expect(PerformanceProfilePreference(suite: profileSuite).profile == .debugLight)

        UserDefaults(suiteName: profileSuite)?.set("unknown", forKey: PerformanceProfilePreference.key)
        #expect(PerformanceProfilePreference(suite: profileSuite).profile == .standard)
    }

    @Test func machineTemplateOnEnginePreservesValidScale() throws {
        let omarchy = try #require(MachineTemplate.named("omarchy"))
        #expect(omarchy.display?.scale == 2)
        let onVirtualization = try #require(omarchy.on(.virtualization))
        #expect(onVirtualization.display?.scale == 2)

        // A display with scale 2 whose raw width exceeds target engine limits gets fitted while keeping scale 2.
        var wide = omarchy
        wide.display = DisplaySpec(width: 4096, height: 2160, scale: 2)
        let fitted = try #require(wide.on(.virtualization))
        #expect(fitted.display?.scale == 2)
        try #require(fitted.display).validate(engine: .virtualization, system: fitted.system)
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
