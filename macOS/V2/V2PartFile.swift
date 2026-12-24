import Foundation
import CryptoKit
import Darwin

enum V2Space {
    static func free(_ dir: URL) -> UInt64 {
        let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = v?.volumeAvailableCapacityForImportantUsage, important > 0 { return UInt64(important) }
        return UInt64(v?.volumeAvailableCapacity ?? 0)
    }
    static func total(_ dir: URL) -> UInt64 {
        UInt64((try? dir.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity ?? 0)
    }
    /// max(512 MiB, 2% of the volume)
    static func margin(_ dir: URL) -> UInt64 { max(512 * 1024 * 1024, total(dir) / 50) }
}

/// Receiver-side part file `<name>.<tid8>.wlpart` and its durable range map `….wlpart.map`.
final class V2PartFile {
    let dir: URL, finalName: String, partURL: URL, mapURL: URL
    let transferId: String, peer: String, modified: Int64
    private let fd: Int32
    var map: V2RangeMap
    let resumed: Bool
    private var hasher = SHA256()
    private var hashedUpto: UInt64 = 0

    private init(dir: URL, finalName: String, partURL: URL, mapURL: URL, transferId: String, peer: String, modified: Int64, fd: Int32, map: V2RangeMap, resumed: Bool) {
        self.dir = dir; self.finalName = finalName; self.partURL = partURL; self.mapURL = mapURL
        self.transferId = transferId; self.peer = peer; self.modified = modified
        self.fd = fd; self.map = map; self.resumed = resumed
    }

    static func paths(_ dir: URL, _ tid: String, _ name: String) -> (URL, URL) {
        let t = String(tid.prefix(8))
        return (dir.appendingPathComponent("\(name).\(t).wlpart"), dir.appendingPathComponent("\(name).\(t).wlpart.map"))
    }

    static func loadMap(_ url: URL, tid: String, peer: String, size: UInt64, modified: Int64, chunk: UInt32) -> V2RangeMap? {
        guard let d = try? Data(contentsOf: url), let o = try? jsonObject(d),
              int(o["v"]) == 1, o["transferId"] as? String == tid, o["peer"] as? String == peer,
              u64(o["size"]) == size, Int64(truncatingIfNeeded: (o["modified"] as? NSNumber)?.int64Value ?? -1) == modified,
              UInt32(int(o["chunkSize"])) == chunk,
              let done = o["done"] as? String, let crc = o["crc"] as? String else { return nil }
        return V2RangeMap.from(size: size, chunkSize: chunk, bitmap: done, crc: crc)
    }

    static func remainingIfOpened(dir: URL, tid: String, peer: String, name: String, size: UInt64, modified: Int64, chunk: UInt32) -> UInt64 {
        let (part, mapU) = paths(dir, tid, V2Names.sanitize(name))
        if let m = loadMap(mapU, tid: tid, peer: peer, size: size, modified: modified, chunk: chunk),
           FileManager.default.fileExists(atPath: part.path) { return size - m.doneBytes }
        return size
    }

    static func open(dir: URL, tid: String, peer: String, name rawName: String, size: UInt64, modified: Int64, chunk: UInt32) throws -> V2PartFile {
        let name = V2Names.sanitize(rawName)
        let (part, mapU) = paths(dir, tid, name)
        if let m = loadMap(mapU, tid: tid, peer: peer, size: size, modified: modified, chunk: chunk),
           let attrs = try? FileManager.default.attributesOfItem(atPath: part.path),
           (attrs[.size] as? NSNumber)?.uint64Value == size {
            let fd = Darwin.open(part.path, O_RDWR)
            if fd >= 0 {
                return V2PartFile(dir: dir, finalName: name, partURL: part, mapURL: mapU, transferId: tid, peer: peer, modified: modified, fd: fd, map: m, resumed: true)
            }
        }
        try? FileManager.default.removeItem(at: mapU)
        let fd = Darwin.open(part.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { throw V2Error.io("Could not create the file in Downloads.") }
        if size > 0 {
            // Reserve the space now so a full disk fails at accept time, not at 95%.
            var store = fstore_t(fst_flags: UInt32(F_ALLOCATECONTIG | F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(size), fst_bytesalloc: 0)
            var r = fcntl(fd, F_PREALLOCATE, &store)
            if r == -1 {
                store.fst_flags = UInt32(F_ALLOCATEALL)
                r = fcntl(fd, F_PREALLOCATE, &store)
            }
            if r == -1 || ftruncate(fd, off_t(size)) != 0 {
                let e = errno
                close(fd)
                try? FileManager.default.removeItem(at: part)
                if e == ENOSPC { throw V2Error.noSpace(needed: size, free: V2Space.free(dir)) }
                throw V2Error.io("Could not reserve space for the file.")
            }
        }
        let pf = V2PartFile(dir: dir, finalName: name, partURL: part, mapURL: mapU, transferId: tid, peer: peer, modified: modified, fd: fd, map: V2RangeMap(size: size, chunkSize: chunk), resumed: false)
        try pf.saveMap()
        return pf
    }

    /// `payload` is the whole DATA payload; the chunk starts after its 16-byte header.
    func writeChunk(offset: UInt64, payload: Data, crc: UInt32) throws {
        let cs = UInt64(map.chunkSize)
        let len = payload.count - V2Wire.dataHeaderLen
        guard offset % cs == 0 else { throw V2Error.protocolError("unaligned chunk") }
        let idx = offset / cs
        guard idx < map.chunks, UInt64(len) == map.chunkLen(idx) else { throw V2Error.protocolError("chunk out of range") }
        try payload.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var done = 0
            let base = raw.baseAddress!.advanced(by: V2Wire.dataHeaderLen)
            while done < len {
                let n = pwrite(fd, base.advanced(by: done), len - done, off_t(offset) + off_t(done))
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == ENOSPC { throw V2Error.noSpace(needed: UInt64(len), free: V2Space.free(dir)) }
                    throw V2Error.io("Could not write to disk.")
                }
                done += n
            }
        }
        map.setDone(idx, crc: crc)
        if offset == hashedUpto {
            hasher.update(data: payload.subdata(in: V2Wire.dataHeaderLen..<payload.count))
            hashedUpto += UInt64(len)
        }
    }

    private func readAt(_ off: UInt64, _ len: Int) throws -> Data {
        var d = Data(count: len)
        try d.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            var got = 0
            while got < len {
                let n = pread(fd, raw.baseAddress!.advanced(by: got), len - got, off_t(off) + off_t(got))
                if n <= 0 { if n < 0 && errno == EINTR { continue }; throw V2Error.io("Could not read back the file.") }
                got += n
            }
        }
        return d
    }

    /// Hash the done prefix, at most `budget` bytes; `tick` runs about every 5 s.
    private func catchUp(budget: UInt64, tick: () throws -> Void) throws {
        let cs = UInt64(map.chunkSize)
        var hashedNow: UInt64 = 0
        var lastTick = Date()
        while hashedUpto < map.size && hashedNow < budget && map.isDone(hashedUpto / cs) {
            let len = Int(map.chunkLen(hashedUpto / cs))
            hasher.update(data: try readAt(hashedUpto, len))
            hashedUpto += UInt64(len)
            hashedNow += UInt64(len)
            if Date().timeIntervalSince(lastTick) > 5 { try tick(); lastTick = Date() }
        }
    }

    /// Call after every write; cheap when nothing is pending. After a resume the prefix that was
    /// already received is hashed a little at a time (64 MiB per call), so ACKs keep flowing.
    func advanceHash() throws {
        let cs = UInt64(map.chunkSize)
        if hashedUpto < map.size && map.isDone(hashedUpto / cs) { try catchUp(budget: 64 << 20, tick: {}) }
    }

    /// Data first, then the map: a chunk is durable only after this.
    func flush() throws {
        if fsync(fd) != 0 { throw V2Error.io("Could not flush to disk.") }
        try saveMap()
    }

    private func saveMap() throws {
        let o: [String: Any] = ["v": 1, "transferId": transferId, "peer": peer, "name": finalName, "size": map.size,
                                "modified": modified, "chunkSize": map.chunkSize, "done": map.bitmapB64, "crc": map.crcB64]
        let tmp = mapURL.appendingPathExtension("tmp")
        do {
            let data = try JSONSerialization.data(withJSONObject: o)
            let tfd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            guard tfd >= 0 else { throw V2Error.io("map") }
            let ok = data.withUnsafeBytes { write(tfd, $0.baseAddress!, data.count) } == data.count && fsync(tfd) == 0
            close(tfd)
            guard ok, rename(tmp.path, mapURL.path) == 0 else {
                let e = errno
                try? FileManager.default.removeItem(at: tmp)
                if e == ENOSPC { throw V2Error.noSpace(needed: 0, free: V2Space.free(dir)) }
                throw V2Error.io("Could not save transfer progress.")
            }
        }
    }

    /// Finish hashing; `tick` runs about every 5 s (the receiver sends PING from it).
    func hashHex(tick: () throws -> Void = {}) throws -> String {
        try catchUp(budget: UInt64.max, tick: tick)
        guard hashedUpto == map.size else { throw V2Error.protocolError("incomplete") }
        return V2Wire.hex(Data(hasher.finalize()))
    }

    func recheckCRCs() throws -> [UInt64] {
        var bad: [UInt64] = []
        for i in 0..<map.chunks {
            let d = try readAt(i * UInt64(map.chunkSize), Int(map.chunkLen(i)))
            if CRC32C.compute(d) != map.crc(i) { map.clear(i); bad.append(i) }
        }
        hasher = SHA256(); hashedUpto = 0
        try saveMap()
        return bad
    }

    func finish() throws -> URL {
        _ = fcntl(fd, F_FULLFSYNC)
        close(fd)
        var target = dir.appendingPathComponent(finalName)
        let ext = (finalName as NSString).pathExtension
        let stem = (finalName as NSString).deletingPathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        guard rename(partURL.path, target.path) == 0 else { throw V2Error.io("Could not rename the finished file.") }
        try? FileManager.default.removeItem(at: mapURL)
        return target
    }

    func discard() { close(fd); try? FileManager.default.removeItem(at: partURL); try? FileManager.default.removeItem(at: mapURL) }
    func closeFile() { close(fd) }
}
