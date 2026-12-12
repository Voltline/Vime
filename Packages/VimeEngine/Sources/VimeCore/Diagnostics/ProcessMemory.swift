import Foundation
#if canImport(os)
import os
#endif

nonisolated enum ProcessMemory {
    /// Bytes the process can still allocate before the system's limit, as
    /// os_proc_available_memory() reports it (0 where no limit is set). Where
    /// that call doesn't exist, such as Android, Int.max: no known limit.
    static func available() -> Int {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        return Int(os_proc_available_memory())
        #else
        return Int.max
        #endif
    }
}
