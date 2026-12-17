import Darwin
import Hypervisor
import Synchronization

// From hv_vm_allocate, whose pages the worker's footprint counts once however the host and the guest share them
// (ADR-0097).
final class GuestRAM: Sendable {
    static let hostPageSize = Int(getpagesize())

    let memory: GuestMemory
    // Tracks whether MADV_FREE_REUSABLE succeeded on this allocation so deflate can pair it with MADV_FREE_REUSE.
    private let usesReusable = Atomic(false)

    init(base: UInt64, size: UInt64) throws {
        var pointer: UnsafeMutableRawPointer?
        try check(hv_vm_allocate(&pointer, Int(size), hv_allocate_flags_t(HV_ALLOCATE_DEFAULT)), "hv_vm_allocate")
        guard let pointer else {
            throw HypervisorError.call("hv_vm_allocate", hv_return_t(truncatingIfNeeded: HV_ERROR))
        }
        memory = GuestMemory(base: base, size: size, pointer: pointer)
    }

    func map() throws {
        try check(
            hv_vm_map(
                memory.pointer, memory.base, Int(memory.size),
                hv_memory_flags_t(HV_MEMORY_READ | HV_MEMORY_WRITE | HV_MEMORY_EXEC)),
            "hv_vm_map")
    }

    // Advises macOS that a host-page-aligned run of guest RAM is free to reclaim (reducing phys_footprint).
    @discardableResult
    func reclaim(offset: Int, length: Int) -> Bool {
        let page = Self.hostPageSize
        guard offset >= 0, length > 0, offset % page == 0, length % page == 0,
            UInt64(offset) <= memory.size, UInt64(length) <= memory.size - UInt64(offset)
        else { return false }
        let pointer = memory.pointer.advanced(by: offset)
        if madvise(pointer, length, MADV_FREE_REUSABLE) == 0 {
            usesReusable.store(true, ordering: .relaxed)
            return true
        }
        return madvise(pointer, length, MADV_FREE) == 0
    }

    // Pairs with MADV_FREE_REUSABLE when the guest deflates pages back into active use.
    func reuse(offset: Int, length: Int) {
        guard usesReusable.load(ordering: .relaxed) else { return }
        let page = Self.hostPageSize
        guard offset >= 0, length > 0, offset % page == 0, length % page == 0,
            UInt64(offset) <= memory.size, UInt64(length) <= memory.size - UInt64(offset)
        else { return }
        _ = madvise(memory.pointer.advanced(by: offset), length, MADV_FREE_REUSE)
    }

    // After the machine's end destroyed the VM.
    deinit {
        hv_vm_deallocate(memory.pointer, Int(memory.size))
    }
}
