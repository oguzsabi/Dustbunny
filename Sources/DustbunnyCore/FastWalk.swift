import Foundation

/// One entry of a folder, as `DirReader` reads it. `name` points into the read buffer: copy it to keep it.
struct DirEntry {
    enum Kind { case file, directory, symlink, other }
    let name: UnsafeBufferPointer<UInt8>
    let kind: Kind
    /// Space on disk: the data fork's and the resource fork's, as `totalFileAllocatedSize` counts it. 0 for folders.
    let allocated: Int64
    /// Length of the data, as `fileSize` gives it. 0 for folders.
    let length: Int64
    let linkCount: UInt32
    let fileID: UInt64
    let device: Int32
    let isMountPoint: Bool
    /// `chflags` flags (`UF_HIDDEN`…).
    let flags: UInt32
    /// The Finder's "has bundle" bit: a folder shown as one item whatever its name.
    let hasBundleBit: Bool

    var nameString: String { String(decoding: name, as: UTF8.self) }
    /// Hidden as Finder and `skipsHiddenFiles` see it: a name starting with a dot, or the hidden flag.
    var isHidden: Bool { name.first == UInt8(ascii: ".") || flags & UInt32(UF_HIDDEN) != 0 }
}

/// Reads a whole folder with `getattrlistbulk`: one system call returns many entries with their sizes, where
/// listing a folder through `URL` makes an object and a dictionary of values for each entry. Read-only.
enum DirReader {
    private static let bufferSize = 128 * 1024

    // <sys/attr.h>. Spelled out: Swift imports some of these macros with different integer types.
    static let cmnReturnedAttrs: UInt32 = 0x8000_0000
    static let cmnName: UInt32 = 0x0000_0001
    static let cmnDevID: UInt32 = 0x0000_0002
    static let cmnObjType: UInt32 = 0x0000_0008
    static let cmnFinderInfo: UInt32 = 0x0000_4000
    static let cmnFlags: UInt32 = 0x0004_0000
    static let cmnFileID: UInt32 = 0x0200_0000
    static let cmnError: UInt32 = 0x2000_0000
    static let dirMountStatus: UInt32 = 0x0000_0004
    static let fileLinkCount: UInt32 = 0x0000_0001
    static let fileDataLength: UInt32 = 0x0000_0200
    static let fileDataAllocSize: UInt32 = 0x0000_0400
    static let fileRsrcAllocSize: UInt32 = 0x0000_2000
    private static let mountPoint: UInt32 = 0x0000_0001  // DIR_MNTSTATUS_MNTPOINT

    /// Calls `body` for each entry of the folder at `path`. False if the folder couldn't be opened or read to
    /// the end (entries already passed to `body` stay passed). Never follows a link at `path` itself.
    static func read(_ path: String, _ body: (DirEntry) -> Void) -> Bool {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = cmnReturnedAttrs | cmnName | cmnDevID | cmnObjType | cmnFinderInfo | cmnFlags | cmnFileID | cmnError
        list.dirattr = dirMountStatus
        // Data and resource fork, not ATTR_FILE_ALLOCSIZE: that one also counts a small compressed file's data kept
        // in an extended attribute (4 KB), which `totalFileAllocatedSize` and so the rest of Dustbunny leave out.
        list.fileattr = fileLinkCount | fileDataLength | fileDataAllocSize | fileRsrcAllocSize
        let buffer = threadBuffer()

        while true {
            let count = getattrlistbulk(fd, &list, buffer, bufferSize, 0)
            if count == 0 { return true }
            if count < 0 { return false }
            var entry = UnsafeRawPointer(buffer)
            let bufferEnd = UnsafeRawPointer(buffer) + bufferSize
            for _ in 0..<count {
                guard bufferEnd - entry >= 4 else { return false }
                let entryLength = Int(entry.loadUnaligned(as: UInt32.self))
                guard entryLength >= 4, entryLength <= bufferEnd - entry else { return false }
                if let e = parse(entry, length: entryLength) { body(e) }
                entry += entryLength
            }
        }
    }

    /// One entry of `getattrlistbulk`'s answer, `length` bytes from `entry`, laid out as asked in `read`. Nil for an
    /// entry the file system couldn't read (skipped, as listing through `URL` does) or one that doesn't hold
    /// together. Never reads outside the entry.
    static func parse(_ entry: UnsafeRawPointer, length: Int) -> DirEntry? {
        let end = entry + length
        var p = entry + 4
        func take<T>(_ type: T.Type, _ size: Int) -> T? {
            guard end - p >= size else { return nil }
            defer { p += size }
            return p.loadUnaligned(as: type)
        }
        // attribute_set_t: common, vol, dir, file, fork.
        guard end - p >= 20 else { return nil }
        let common = p.loadUnaligned(as: UInt32.self)
        let dirAttrs = p.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
        let fileAttrs = p.loadUnaligned(fromByteOffset: 12, as: UInt32.self)
        p += 20
        // The error comes right after the returned set, before the name (getattrlistbulk(2)).
        if common & cmnError != 0 {
            guard let error = take(UInt32.self, 4), error == 0 else { return nil }
        }
        guard common & cmnName != 0, common & cmnObjType != 0 else { return nil }
        // attrreference_t: offset from itself, and length counting the closing NUL.
        let reference = p
        guard let offset = take(Int32.self, 4), let size = take(UInt32.self, 4) else { return nil }
        let nameStart = reference + Int(offset)
        let nameCount = Int(size) - 1
        guard nameCount > 0, nameStart >= entry + 4, end - nameStart >= nameCount else { return nil }
        let name = UnsafeBufferPointer(start: nameStart.assumingMemoryBound(to: UInt8.self), count: nameCount)

        var device: Int32 = 0
        if common & cmnDevID != 0 { guard let v = take(Int32.self, 4) else { return nil }; device = v }
        guard let type = take(UInt32.self, 4) else { return nil }
        var hasBundleBit = false
        if common & cmnFinderInfo != 0 {
            // FileInfo.fdFlags and FolderInfo.frFlags both sit at byte 8, big-endian; kHasBundle is 0x2000.
            guard end - p >= 32 else { return nil }
            hasBundleBit = UInt16(bigEndian: p.loadUnaligned(fromByteOffset: 8, as: UInt16.self)) & 0x2000 != 0
            p += 32
        }
        var flags: UInt32 = 0
        if common & cmnFlags != 0 { guard let v = take(UInt32.self, 4) else { return nil }; flags = v }
        var fileID: UInt64 = 0
        if common & cmnFileID != 0 { guard let v = take(UInt64.self, 8) else { return nil }; fileID = v }
        var isMountPoint = false
        if dirAttrs & dirMountStatus != 0 {
            guard let v = take(UInt32.self, 4) else { return nil }
            isMountPoint = v & mountPoint != 0
        }
        var links: UInt32 = 1
        if fileAttrs & fileLinkCount != 0 { guard let v = take(UInt32.self, 4) else { return nil }; links = v }
        var length: Int64 = 0
        if fileAttrs & fileDataLength != 0 { guard let v = take(Int64.self, 8) else { return nil }; length = v }
        var allocated: Int64 = 0
        if fileAttrs & fileDataAllocSize != 0 { guard let v = take(Int64.self, 8) else { return nil }; allocated += v }
        if fileAttrs & fileRsrcAllocSize != 0 { guard let v = take(Int64.self, 8) else { return nil }; allocated += v }
        let kind: DirEntry.Kind
        switch type {
        case 1: kind = .file       // VREG
        case 2: kind = .directory  // VDIR
        case 5: kind = .symlink    // VLNK
        default: kind = .other
        }
        return DirEntry(name: name, kind: kind, allocated: allocated, length: length, linkCount: links,
                        fileID: fileID, device: device, isMountPoint: isMountPoint, flags: flags,
                        hasBundleBit: hasBundleBit)
    }

    /// One buffer per thread, kept: a fresh one for every folder costs the kernel new zeroed pages each time.
    private static let bufferKey: pthread_key_t = {
        var key = pthread_key_t()
        pthread_key_create(&key) { $0.deallocate() }
        return key
    }()

    private static func threadBuffer() -> UnsafeMutableRawPointer {
        if let b = pthread_getspecific(bufferKey) { return b }
        let b = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        pthread_setspecific(bufferKey, b)
        return b
    }

    static func join(_ dir: String, _ name: UnsafeBufferPointer<UInt8>) -> String {
        let n = String(decoding: name, as: UTF8.self)
        return dir.hasSuffix("/") ? dir + n : dir + "/" + n
    }
}

/// Runs jobs that make more jobs (folders that hold folders) on several threads at once. The calling thread
/// works too, so a walk always makes progress, and it is the one that checks for cancellation and reports
/// progress: `Task.isCancelled` only answers on the task's own thread. Each job opens at most one folder at a
/// time, so the walk never holds more than `width` folders open.
final class WorkPool<Job>: @unchecked Sendable {
    private let cond = NSCondition()
    private var jobs: [Job]
    private var active = 0
    private var stopped = false
    private var helpers = 0
    private var finished = 0
    private let width: Int
    private let work: (Job, inout [Job]) -> Void
    private let qos: QualityOfService

    /// Six threads read a home folder about 6x faster than one, with less processor time than the old walker;
    /// more only make the file system's locks busier (12: the same time, twice the processor time).
    static var defaultWidth: Int { Walks.sideBySide ? 1 : min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 6) }
    /// Folders read before a walk starts helpers.
    static var warmup: Int { 24 }

    /// Runs `work` on every job, starting from `roots`, until none are left or `shouldStop` (asked on the
    /// calling thread between jobs) says to stop. `tick` runs on the calling thread about every `tickEvery`.
    static func run(_ roots: [Job], width: Int = defaultWidth, shouldStop: () -> Bool = { false },
                    tick: () -> Void = {}, tickEvery: TimeInterval = 0.25,
                    work: @escaping (Job, inout [Job]) -> Void) {
        let pool = WorkPool(roots, width: width, work: work)
        Helpers.shared.enter()
        defer { Helpers.shared.leave() }
        pool.drive(shouldStop: shouldStop, tick: tick, tickEvery: tickEvery)
    }

    private init(_ roots: [Job], width: Int, work: @escaping (Job, inout [Job]) -> Void) {
        jobs = roots.reversed()
        self.width = max(1, width)
        self.work = work
        qos = Thread.current.qualityOfService
    }

    /// The calling thread's loop: work like a helper, but wake now and then to check `shouldStop` and `tick`.
    private func drive(shouldStop: () -> Bool, tick: () -> Void, tickEvery: TimeInterval) {
        var lastTick = Date()
        cond.lock()
        while true {
            if !stopped && shouldStop() { stopped = true; cond.broadcast() }
            if Date().timeIntervalSince(lastTick) >= tickEvery {
                cond.unlock(); tick(); lastTick = Date(); cond.lock()
            }
            if stopped || (jobs.isEmpty && active == 0) { break }
            guard let job = jobs.popLast() else {
                _ = cond.wait(until: Date().addingTimeInterval(0.05))
                continue
            }
            active += 1
            cond.unlock()
            runOne(job)
            cond.lock()
        }
        // Helpers still finishing a job write into the same results: wait for those. A helper that hasn't started
        // holds no job and, when it starts, finds nothing to do, so the walk never waits on one.
        while active > 0 { cond.wait() }
        cond.unlock()
    }

    private func helperLoop() {
        cond.lock()
        while true {
            if stopped || (jobs.isEmpty && active == 0) { break }
            guard let job = jobs.popLast() else { cond.wait(); continue }
            active += 1
            cond.unlock()
            runOne(job)
            cond.lock()
        }
        helpers -= 1
        cond.broadcast()
        cond.unlock()
    }

    /// Called without the lock; returns without it.
    private func runOne(_ job: Job) {
        var more: [Job] = []
        work(job, &more)
        cond.lock()
        jobs += more.reversed()
        active -= 1
        finished += 1
        // Start helpers only for a walk that turns out big: most folders measured are a handful of folders, done
        // sooner by one thread than by starting others.
        var wanted = 0
        if !stopped && finished >= WorkPool.warmup && jobs.count > 1 && helpers < width - 1 {
            wanted = min(width - 1 - helpers, jobs.count - 1)
            helpers += wanted
        }
        if !more.isEmpty || active == 0 || stopped { cond.broadcast() }
        cond.unlock()
        if wanted > 0 {
            let given = Helpers.shared.help(wanted, qos: qos) { self.helperLoop() }
            if given < wanted {
                cond.lock()
                helpers -= wanted - given
                cond.unlock()
            }
        }
    }
}

enum Walks {
    /// Set while walks already run side by side, like Smart Scan's rules: helpers there gain no time, and their
    /// processor time goes to waiting on the file system's locks.
    @TaskLocal static var sideBySide = false
}

/// Threads that help walks, shared by all of them and kept a few seconds between walks, so measuring hundreds
/// of folders in a row doesn't start and stop threads for each. Threads of their own, not Dispatch: a walk often
/// runs on a Swift concurrency thread, and Dispatch may hold back new work while those are blocked.
///
/// At most one thread per processor core walks at a time, every walk's own thread counted: when Smart Scan's
/// rules walk side by side they get no helpers (more threads there only wait on the file system's locks), and a
/// walk on its own, like the Space Map, gets the rest.
final class Helpers: @unchecked Sendable {
    static let shared = Helpers(limit: ProcessInfo.processInfo.activeProcessorCount)
    private let cond = NSCondition()
    private var tasks: [() -> Void] = []
    /// Walking threads, callers and helpers, not counting idle helpers.
    private var busy = 0
    private var idle = 0
    private var threads = 0
    private let limit: Int
    /// An idle helper exits after this long.
    private let linger: TimeInterval

    init(limit: Int, linger: TimeInterval = 5) {
        self.limit = max(1, limit)
        self.linger = linger
    }

    /// A walk's own thread starts walking. Never refused: it can take the count over the limit.
    func enter() { cond.lock(); busy += 1; cond.unlock() }
    func leave() { cond.lock(); busy -= 1; cond.unlock() }

    /// Runs `body` on up to `wanted` helper threads; fewer, or none, when other walks use the cores. Returns how many.
    func help(_ wanted: Int, qos: QualityOfService, _ body: @escaping () -> Void) -> Int {
        cond.lock()
        let n = max(0, min(wanted, limit - busy))
        busy += n
        for _ in 0..<n { tasks.append(body) }
        let wake = min(n, idle)
        let spawn = n - wake
        threads += spawn
        if wake > 0 { cond.broadcast() }
        cond.unlock()
        for _ in 0..<spawn {
            let t = Thread { self.loop() }
            t.qualityOfService = qos
            t.start()
        }
        return n
    }

    var threadCount: Int { cond.lock(); defer { cond.unlock() }; return threads }

    private func loop() {
        cond.lock()
        while true {
            if let task = tasks.popLast() {
                cond.unlock()
                task()
                cond.lock()
                busy -= 1
                continue
            }
            idle += 1
            let woke = cond.wait(until: Date().addingTimeInterval(linger))
            idle -= 1
            if !woke && tasks.isEmpty { break }
        }
        threads -= 1
        cond.unlock()
    }
}
