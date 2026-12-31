import Darwin
import Foundation

/// Kernel-verified identity for a process.
///
/// A PID alone is not an identity: PIDs are reused, so acting on a bare PID
/// risks signalling something that has nothing to do with Whisplet. Pairing the
/// PID with the kernel's own record of when that process started, plus its
/// executable path, makes the identity exact.
struct ProcessIdentity: Codable, Equatable, Sendable {
    let pid: Int32
    /// Kernel process start time. Survives PID reuse: a recycled PID has a
    /// different start time.
    let startTimeSeconds: Int64
    let startTimeMicroseconds: Int32
    /// Absolute path of the running executable.
    let executablePath: String

    /// Read the kernel's current identity for `pid`, or nil if no such process.
    static func current(pid: Int32) -> ProcessIdentity? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        // A zeroed record means the PID is not live.
        guard info.kp_proc.p_pid == pid else { return nil }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let written = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let path = written > 0 ? String(cString: pathBuffer) : ""

        return ProcessIdentity(
            pid: pid,
            startTimeSeconds: Int64(info.kp_proc.p_starttime.tv_sec),
            startTimeMicroseconds: Int32(info.kp_proc.p_starttime.tv_usec),
            executablePath: path)
    }

    /// This process, right now.
    static var currentProcess: ProcessIdentity {
        current(pid: getpid())
            ?? ProcessIdentity(
                pid: getpid(), startTimeSeconds: 0, startTimeMicroseconds: 0, executablePath: "")
    }

    /// True when the process currently holding this PID is the very same process
    /// that was recorded — same start instant, same executable.
    var isStillTheSameProcess: Bool {
        guard let live = Self.current(pid: pid) else { return false }
        return live.startTimeSeconds == startTimeSeconds
            && live.startTimeMicroseconds == startTimeMicroseconds
            && live.executablePath == executablePath
    }
}

/// One server child, together with the process that started it.
///
/// The owner matters as much as the child. A child whose owner is still alive is
/// somebody's working server — ours, or another running copy of Whisplet — and
/// must never be signalled. Only a child whose owner is gone is an orphan.
struct ChildRecord: Codable, Equatable, Sendable {
    let child: ProcessIdentity
    let owner: ProcessIdentity
}

/// Durable record of the child processes this runtime started.
///
/// It exists for one reason: if the app crashes, its `llama-server` children
/// survive, holding GPU memory and their ports. On the next start this registry
/// lets the runtime clean up **its own orphans**.
///
/// Two safety rules, both absolute:
///
/// - A child is signalled only when its **owner is provably gone** and the child
///   is still the identical process that was recorded. A live owner's child is
///   left running and its record is preserved.
/// - Identity is always the kernel's: PID plus start instant plus executable.
///   Nothing is ever matched by process name, model path or port.
struct OwnedChildRegistry: Sendable {
    let fileURL: URL

    init(stagingDirectory: URL) {
        self.fileURL = stagingDirectory.appendingPathComponent("owned-children.json")
    }

    private struct File: Codable {
        var entries: [String: ChildRecord]
    }

    /// Entries are keyed by role *and* owner PID, so two running copies of
    /// Whisplet sharing a staging folder cannot overwrite each other's records.
    private static func key(role: TextModelRole, owner: ProcessIdentity) -> String {
        "\(role.rawValue)#\(owner.pid)"
    }

    private func load() -> [String: ChildRecord] {
        guard let data = try? Data(contentsOf: fileURL),
            let file = try? JSONDecoder().decode(File.self, from: data)
        else { return [:] }
        return file.entries
    }

    private func save(_ entries: [String: ChildRecord]) {
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(File(entries: entries)) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func record(
        role: TextModelRole, child: ProcessIdentity,
        owner: ProcessIdentity = .currentProcess
    ) {
        var entries = load()
        entries[Self.key(role: role, owner: owner)] = ChildRecord(child: child, owner: owner)
        save(entries)
    }

    func clear(role: TextModelRole, owner: ProcessIdentity = .currentProcess) {
        var entries = load()
        entries.removeValue(forKey: Self.key(role: role, owner: owner))
        save(entries)
    }

    /// The child this owner recorded for `role`, if any.
    func recorded(role: TextModelRole, owner: ProcessIdentity = .currentProcess) -> ProcessIdentity?
    {
        load()[Self.key(role: role, owner: owner)]?.child
    }

    /// Terminate orphans left by a previous run, and only those.
    ///
    /// A record survives untouched whenever its owner is still alive — that
    /// covers our own healthy servers on a repeat `configure`, and another
    /// running copy of Whisplet. `signal` is injectable purely so tests can
    /// prove the decision without killing anything.
    @discardableResult
    func reclaimStaleChildren(
        signal: (Int32) -> Void = { kill($0, SIGTERM) }
    ) -> [ProcessIdentity] {
        let entries = load()
        guard !entries.isEmpty else { return [] }

        var kept: [String: ChildRecord] = [:]
        var reclaimed: [ProcessIdentity] = []

        for (key, record) in entries {
            // A live owner's child is a working server, not an orphan. This is
            // what stops a repeat configure from killing our own warm servers,
            // and stops one copy of Whisplet from killing another's.
            if record.owner.isStillTheSameProcess {
                kept[key] = record
                continue
            }
            // Owner is gone. Signal the child only if it is still, exactly, the
            // process we recorded. Otherwise the PID has been recycled and the
            // record is simply dropped.
            if record.child.isStillTheSameProcess {
                signal(record.child.pid)
                reclaimed.append(record.child)
            }
        }

        save(kept)
        return reclaimed
    }
}
