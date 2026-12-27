import Foundation
import DiskArbitration

/// Stops macOS from auto-mounting optical discs while the app is talking to the burner.
///
/// Every time cdrecord/mkisofs releases the drive, diskarbitrationd re-probes the disc and mounts
/// it 2–3 s later. The next tool then fails with "Unable to get exclusive access to device".
/// While held, mount requests for CD/DVD/BD media are declined; other disks are never affected.
final class DiscHold: @unchecked Sendable {
    private let session = DASessionCreate(kCFAllocatorDefault)
    private let queue = DispatchQueue(label: "burningarchive.dischold")
    private let lock = NSLock()
    private var holders = 0
    private var releaseAfter = Date.distantPast

    /// The re-probe comes a few seconds after the last command, so keep holding a little longer.
    private static let linger: TimeInterval = 12

    init() {
        guard let session else { return }
        DARegisterDiskMountApprovalCallback(session, nil, { disk, ctx in
            guard let ctx else { return nil }
            let hold = Unmanaged<DiscHold>.fromOpaque(ctx).takeUnretainedValue()
            guard hold.isActive, DiscHold.isOptical(disk) else { return nil }
            return Unmanaged.passRetained(
                DADissenterCreate(kCFAllocatorDefault, DAReturn(kDAReturnBusy), "BurningArchive is using the disc" as CFString))
        }, Unmanaged.passUnretained(self).toOpaque())
        DASessionSetDispatchQueue(session, queue)
    }

    deinit { if let session { DASessionSetDispatchQueue(session, nil) } }

    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return holders > 0 || Date() < releaseAfter
    }

    func begin() { lock.lock(); holders += 1; lock.unlock() }

    func end() {
        lock.lock()
        holders = max(0, holders - 1)
        releaseAfter = Date().addingTimeInterval(Self.linger)
        lock.unlock()
    }

    /// Lets macOS mount discs again right away (used when quitting).
    func releaseNow() { lock.lock(); holders = 0; releaseAfter = .distantPast; lock.unlock() }

    private static func isOptical(_ disk: DADisk) -> Bool {
        guard let d = DADiskCopyDescription(disk) as? [String: Any],
              let kind = d[kDADiskDescriptionMediaKindKey as String] as? String else { return false }
        return ["IOCDMedia", "IODVDMedia", "IOBDMedia"].contains(kind)
    }
}
