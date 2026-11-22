import Foundation
import Darwin

/// The extension's own memory, as iOS counts it against the jetsam limit.
public enum ProcessMemory {
    /// `phys_footprint` from `TASK_VM_INFO`: the number jetsam compares with
    /// the process limit. Nil if the kernel call fails.
    public static func physicalFootprint() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int(info.phys_footprint)
    }

    /// `os_proc_available_memory()`: bytes left before the limit. iOS only;
    /// nil on macOS, where the call doesn't exist.
    public static func available() -> Int? {
        #if os(iOS)
        return Int(os_proc_available_memory())
        #else
        return nil
        #endif
    }

    /// One reading of both, plus their sum: the effective limit (S4 step 1).
    public struct Reading: Codable, Equatable, Sendable {
        public var footprint: Int?
        public var available: Int?
        public var effectiveLimit: Int? {
            guard let footprint, let available, available > 0 else { return nil }
            return footprint + available
        }

        public init(footprint: Int?, available: Int?) {
            self.footprint = footprint
            self.available = available
        }
    }

    public static func read() -> Reading { Reading(footprint: physicalFootprint(), available: available()) }
}
