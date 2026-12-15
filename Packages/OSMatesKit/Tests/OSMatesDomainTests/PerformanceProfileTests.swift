import Foundation
import OSMatesDomain
import Testing

@Suite struct PerformanceProfileTests {
    @Test func frameRatesMatchProfile() {
        #expect(PerformanceProfile.allCases == [.standard, .debugLight])
        #expect(PerformanceProfile.standard.maxFrameRate == 120)
        #expect(PerformanceProfile.standard.preferredFrameRate == 60)
        #expect(PerformanceProfile.debugLight.maxFrameRate == 30)
        #expect(PerformanceProfile.debugLight.preferredFrameRate == 30)
    }

    @Test func roundTripsThroughJSON() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for profile in PerformanceProfile.allCases {
            let encoded = try encoder.encode(profile)
            let raw = String(decoding: encoded, as: UTF8.self)
            #expect(raw == "\"\(profile.rawValue)\"")
            let decoded = try decoder.decode(PerformanceProfile.self, from: encoded)
            #expect(decoded == profile)
        }
    }
}
