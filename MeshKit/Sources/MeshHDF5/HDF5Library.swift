import CHDF5
import Foundation

/// The HDF5 library as a whole (DESIGN.md §7): set up once, its version and license.
///
/// **Threads.** HDF5 is built thread-safe: one global lock around every HDF5 call. Any task may
/// call into it, but calls never run at the same time, so readers make few, large calls (one
/// `HDF5Dataset.read(into:)` per array, straight into its final `SharedArray`). For contiguous,
/// unfiltered datasets, `HDF5Dataset.storedBytes` gives the bytes' place in the file, so a reader
/// can map the file and convert them in parallel without HDF5 (and without its lock).
public enum HDF5Library {
    /// "2.2.0", from the headers (no call into the library).
    public static let version = "\(H5_VERS_MAJOR).\(H5_VERS_MINOR).\(H5_VERS_RELEASE)"

    /// The license text shipped with the app (shown from the About window).
    public static var licenseURL: URL? {
        Bundle.module.url(forResource: "HDF5-LICENSE", withExtension: "txt")
    }

    /// Opens the library once: no filter plugins are ever loaded from disk (Hardened Runtime would
    /// refuse them anyway, and a plugin path set in the environment shouldn't change what we run).
    private static let opened: Bool = {
        guard H5open() >= 0 else { return false }
        _ = H5PLset_loading_state(0)
        return true
    }()

    /// Runs an HDF5 call sequence. Error stacks are per thread in the thread-safe build, so the
    /// automatic printing to stderr is turned off on the calling thread each time; errors are
    /// reported as `HDF5Error` instead.
    static func call<T>(_ body: () throws -> T) throws -> T {
        guard opened else { throw HDF5Error.libraryUnavailable }
        _ = H5Eset_auto2(HDF5ID.defaultErrorStack, nil, nil)
        return try body()
    }
}

/// Why an HDF5 operation failed. `path` is the object's path in the file, e.g. "/Base/Zone 1".
public enum HDF5Error: Error, Equatable, LocalizedError {
    case libraryUnavailable
    case notHDF5(path: String)
    case cannotOpen(path: String)
    case missing(path: String)
    case readFailed(path: String)
    case wrongType(path: String)
    case writeFailed(path: String)
    case tooSmall(path: String, needed: Int, available: Int)

    public var errorDescription: String? {
        switch self {
        case .libraryUnavailable: String(localized: "The HDF5 library couldn’t be started.")
        case .notHDF5(let path): String(localized: "“\(path)” isn’t an HDF5 file.")
        case .cannotOpen(let path): String(localized: "“\(path)” couldn’t be opened.")
        case .missing(let path): String(localized: "The file has no “\(path)”.")
        case .readFailed(let path): String(localized: "“\(path)” couldn’t be read.")
        case .wrongType(let path): String(localized: "“\(path)” doesn’t have the expected type.")
        case .writeFailed(let path): String(localized: "“\(path)” couldn’t be written.")
        case .tooSmall(let path, let needed, let available):
            String(localized: "“\(path)” has \(needed) values, but there’s room for \(available).")
        }
    }
}

/// HDF5's "(hid_t) 0" macros, which Swift imports as `Int32`.
enum HDF5ID {
    static let defaultList = hid_t(H5P_DEFAULT)
    static let all = hid_t(H5S_ALL)
    static let defaultErrorStack = hid_t(H5E_DEFAULT)
}

/// An open HDF5 identifier, closed when the last reference goes. Opaque outside MeshHDF5.
/// Sendable: the library is thread-safe, and the identifier itself never changes.
public final class HDF5Handle: @unchecked Sendable {
    let id: hid_t
    private let close: @convention(c) (hid_t) -> herr_t

    init?(_ id: hid_t, close: @escaping @convention(c) (hid_t) -> herr_t) {
        guard id >= 0 else { return nil }
        self.id = id
        self.close = close
    }

    deinit { _ = close(id) }
}
