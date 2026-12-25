import CZsign
import Foundation

/// The signed IPA. Usually never written out: a plan, read on demand from the original IPA
/// and the few files signing changed. Its work folder (and the plan's hold on the original
/// IPA) lasts until this is released.
final class SignedPackage: @unchecked Sendable {
    let size: UInt64
    private let plan: UnsafeMutableRawPointer?
    private let file: Int32
    private let folder: URL

    /// Work folders of packages still alive, which a new sign must leave alone.
    private static let live = NSLock()
    nonisolated(unsafe) private static var folders = Set<String>()

    static func inUse(_ folder: URL) -> Bool {
        live.withLock { folders.contains(folder.path) }
    }

    init(plan: UnsafeMutableRawPointer, folder: URL) {
        self.plan = plan
        self.file = -1
        self.size = czsign_plan_size(plan)
        self.folder = folder
        Self.live.withLock { _ = Self.folders.insert(folder.path) }
    }

    init(file url: URL, folder: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw APIError(errorDescription: "The signed IPA is missing.") }
        var info = stat()
        fstat(fd, &info)
        self.plan = nil
        self.file = fd
        self.size = UInt64(info.st_size)
        self.folder = folder
        Self.live.withLock { _ = Self.folders.insert(folder.path) }
    }

    /// Up to `count` bytes at `offset`; empty past the end, nil on a read error. Thread-safe.
    func read(at offset: UInt64, count: Int) -> Data? {
        guard offset < size else { return Data() }
        let length = Int(min(UInt64(count), size - offset))
        var data = Data(count: length)
        let got: Int = data.withUnsafeMutableBytes { buffer in
            if let plan { return Int(czsign_plan_read(plan, offset, buffer.baseAddress, length)) }
            var done = 0
            while done < length {
                let n = pread(file, buffer.baseAddress! + done, length - done, off_t(offset) + off_t(done))
                if n <= 0 { return n < 0 ? -1 : done }
                done += n
            }
            return done
        }
        guard got >= 0 else { return nil }
        if got < length { data.removeSubrange(got...) }
        return data
    }

    deinit {
        if let plan { czsign_plan_free(plan) }
        if file >= 0 { close(file) }
        let folder = folder
        Self.live.withLock { _ = Self.folders.remove(folder.path) }
        Signer.discard(folder)
    }
}

struct SignedApp {
    let package: SignedPackage
    let bundleID: String
    let version: String
    let title: String
    /// Its profile lets it use more memory than other apps.
    var moreMemory = false
    /// The app's icon (PNG), when it ships one outside its asset catalogue.
    var icon: Data? = nil
    /// How long each step took, in order.
    var timings: [(step: String, seconds: Double)] = []
    /// How long it all took, leaving out any wait for the user's answer about extensions.
    var seconds = 0.0
}
