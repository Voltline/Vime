@_exported import Android

// Packages that `#if canImport(Darwin)` see this module once it is built, so
// whether they take their Darwin paths depends on build order. The Darwin
// calls they make get Android stand-ins here, so either order compiles.

/// Bionic has no sysctl names; callers fall back as on a failed lookup.
public func sysctlbyname(_ name: UnsafePointer<CChar>!, _ oldp: UnsafeMutableRawPointer!,
                         _ oldlenp: UnsafeMutablePointer<Int>!, _ newp: UnsafeMutableRawPointer!,
                         _ newlen: Int) -> Int32 { -1 }
