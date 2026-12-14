import Darwin
import Foundation
import Synchronization

// What a vCPU's thread does with it: create it, then run it until the machine stops.
protocol ThreadedCPU: AnyObject, Sendable {
    var index: Int { get }
    // On the thread that then runs it.
    func create() throws
    func run()
}

extension VirtualCPU: ThreadedCPU {}

// Hypervisor.framework keeps the redistributors in the GIC's saved data in the order their vCPUs were created, so a
// machine creates its vCPUs one at a time in index order: a restore then puts each redistributor's state back on the
// vCPU it was saved from (ADR-0064).
enum VirtualCPUThreads {
    // A thread for each vCPU, which creates it and runs it. Returns once every vCPU exists, or throws the first error,
    // after which no other vCPU is created. Each thread is in `running` until it ends.
    static func start(
        _ cpus: [some ThreadedCPU], qualityOfService: QualityOfService, preciseTimers: Bool = false,
        running: DispatchGroup
    ) throws {
        for cpu in cpus.sorted(by: { $0.index < $1.index }) {
            let created = DispatchSemaphore(value: 0)
            let failure = Mutex<(any Error)?>(nil)
            running.enter()
            let thread = Thread {
                if preciseTimers { lowerTimerLatency() }
                do {
                    try cpu.create()
                    created.signal()
                    cpu.run()
                } catch {
                    failure.withLock { $0 = error }
                    created.signal()
                }
                running.leave()
            }
            thread.name = "vCPU \(cpu.index)"
            thread.qualityOfService = qualityOfService
            thread.start()
            created.wait()
            if let error = failure.withLock({ $0 }) { throw error }
        }
    }

    // Latency tier 0 cuts the leeway of Hypervisor.framework's wait at WFI from half the wait to an eighth, at most
    // 2 ms, for the timers the timer wake does not see (ADR-0253).
    private static func lowerTimerLatency() {
        let tier = thread_latency_qos_t(LATENCY_QOS_TIER_0.rawValue)
        _ = TimerWake.setThreadPolicy(
            THREAD_LATENCY_QOS_POLICY, thread_latency_qos_policy_data_t(thread_latency_qos_tier: tier))
    }
}
