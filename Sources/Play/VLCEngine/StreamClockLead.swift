// impl: PLAY-CLOCK-001…003 — the picture's clock.
//
// libvlc reports MPEG transport and program streams on a clock of its own that
// runs ~0.7 s ahead of the picture on screen (SPEC/playback/stream-clock.md:
// measured frame by frame, and read in libvlc 3.0's demuxers). This file reads,
// from the file's own clocks, by how much — and takes it off every reported
// time and length before anything in the app sees them. Bytes and integers in,
// integers out; `MediaPlayer` is the only caller.

import Foundation

/// impl: PLAY-CLOCK-001/002 — how far libvlc's reported time runs ahead of the
/// picture for one file.
struct StreamClockLead: Equatable, Sendable {
    enum Container: String, Sendable { case mpegts, mpegps }

    let container: Container
    let ms: Int

    /// libvlc's TS length is `last DTS − first PCR` and carries the lead; its PS
    /// length is first-to-last PTS and carries none.
    var correctsLength: Bool { container == .mpegts }

    /// A lead outside this is not a multiplexer's delay but a stream misread.
    static let plausibleMs = 1...10_000
    /// The first 64 KB decide whether a file is either kind. A TS's first PCR
    /// and picture are in its opening packets; a PS's lead is a median that
    /// wants seconds of it, so up to 4 MB is read for one.
    static let sniffBytes = 64 * 1024
    static let maxBytes = 4 * 1024 * 1024

    /// impl: PLAY-CLOCK-001/002 — reads the file: call it off the main thread.
    static func read(url: URL) -> StreamClockLead? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard var data = try? handle.read(upToCount: sniffBytes) else { return nil }
        let head = [UInt8](data)
        let isTransportStream = packetLayout(head) != nil
        guard isTransportStream || startsProgramStream(head) else { return nil }
        if isTransportStream, let lead = parse(data) { return lead }
        if data.count == sniffBytes, let rest = try? handle.read(upToCount: maxBytes - sniffBytes) {
            data.append(rest)
        }
        return parse(data)
    }

    /// impl: PLAY-CLOCK-001/002 — `nil` for anything that is neither, or whose
    /// clocks do not give a plausible lead.
    static func parse(_ data: Data) -> StreamClockLead? {
        let bytes = [UInt8](data)
        if let layout = packetLayout(bytes) { return transportStream(bytes, layout: layout) }
        if startsProgramStream(bytes) { return programStream(bytes) }
        return nil
    }

    // MARK: - MPEG-TS (PLAY-CLOCK-001)

    /// MPEG-1/2 video, MPEG-4 Part 2, H.264, MVC, HEVC, AVS, Dirac, VC-1.
    private static let videoStreamTypes: Set<UInt8> = [0x01, 0x02, 0x10, 0x1B, 0x20, 0x24,
                                                       0x42, 0xD1, 0xEA]

    /// The packet size and the first sync byte's offset, when five sync bytes
    /// line up: 188 (TS), 192 (M2TS's arrival stamp first), 204 (with parity).
    private static func packetLayout(_ b: [UInt8]) -> (size: Int, start: Int)? {
        for start in 0..<min(b.count, 1024) where b[start] == 0x47 {
            for size in [188, 192, 204] where start + 4 * size < b.count {
                if (1...4).allSatisfy({ b[start + $0 * size] == 0x47 }) { return (size, start) }
            }
        }
        return nil
    }

    /// The first program's first PCR against its picture's first PTS — the
    /// pair libvlc's TS time is the difference of (`latest PCR − first PCR`).
    private static func transportStream(_ b: [UInt8], layout: (size: Int, start: Int)) -> StreamClockLead? {
        var pmtPID: Int?
        var program: (pcrPID: Int, picturePID: Int)?
        var firstPCR: [Int: Int64] = [:]
        var firstPTS: [Int: Int64] = [:]
        var at = layout.start
        while at + 188 <= b.count {
            defer { at += layout.size }
            guard b[at] == 0x47 else { continue }
            let pid = Int(b[at + 1] & 0x1F) << 8 | Int(b[at + 2])
            let control = b[at + 3] >> 4 & 0x3
            var payload = at + 4
            if control & 0x2 != 0 {
                let length = Int(b[at + 4])
                if length >= 7, b[at + 5] & 0x10 != 0, firstPCR[pid] == nil {
                    firstPCR[pid] = pcrBase(b, at + 6)
                }
                payload = at + 5 + length
            }
            let end = at + 188
            if control & 0x1 != 0, b[at + 1] & 0x40 != 0, payload < end {
                if pid == 0 {
                    if pmtPID == nil { pmtPID = firstProgramMapPID(b, payload, end) }
                } else if pid == pmtPID {
                    if program == nil { program = programClocks(b, payload, end) }
                } else if firstPTS[pid] == nil, let pts = pesPTS(b, payload, end) {
                    firstPTS[pid] = pts
                }
            }
            if let program, let pcr = firstPCR[program.pcrPID], let pts = firstPTS[program.picturePID] {
                return lead(.mpegts, ticks: wrapped(pts - pcr))
            }
        }
        return nil
    }

    /// The PAT's first program (number 0 is the network PID, not a program).
    private static func firstProgramMapPID(_ b: [UInt8], _ payload: Int, _ end: Int) -> Int? {
        let s = payload + 1 + Int(b[payload])
        guard s + 8 <= end, b[s] == 0x00 else { return nil }
        let sectionEnd = min(s + 3 + (Int(b[s + 1] & 0x0F) << 8 | Int(b[s + 2])) - 4, end)
        var i = s + 8
        while i + 4 <= sectionEnd {
            if Int(b[i]) << 8 | Int(b[i + 1]) != 0 { return Int(b[i + 2] & 0x1F) << 8 | Int(b[i + 3]) }
            i += 4
        }
        return nil
    }

    /// The PMT's PCR PID and its first video stream — or its first stream of
    /// any kind when it has no video.
    private static func programClocks(_ b: [UInt8], _ payload: Int, _ end: Int) -> (pcrPID: Int, picturePID: Int)? {
        let s = payload + 1 + Int(b[payload])
        guard s + 12 <= end, b[s] == 0x02 else { return nil }
        let sectionEnd = min(s + 3 + (Int(b[s + 1] & 0x0F) << 8 | Int(b[s + 2])) - 4, end)
        let pcrPID = Int(b[s + 8] & 0x1F) << 8 | Int(b[s + 9])
        var i = s + 12 + (Int(b[s + 10] & 0x0F) << 8 | Int(b[s + 11]))
        var firstStream: Int?
        while i + 5 <= sectionEnd {
            let pid = Int(b[i + 1] & 0x1F) << 8 | Int(b[i + 2])
            if videoStreamTypes.contains(b[i]) { return (pcrPID, pid) }
            if firstStream == nil { firstStream = pid }
            i += 5 + (Int(b[i + 3] & 0x0F) << 8 | Int(b[i + 4]))
        }
        return firstStream.map { (pcrPID, $0) }
    }

    /// A PES that starts in this payload, if its MPEG-2 header carries a PTS.
    private static func pesPTS(_ b: [UInt8], _ p: Int, _ end: Int) -> Int64? {
        guard p + 14 <= end, b[p] == 0, b[p + 1] == 0, b[p + 2] == 1,
              b[p + 6] & 0xC0 == 0x80, b[p + 7] & 0x80 != 0 else { return nil }
        return timestamp(b, p + 9)
    }

    /// A PCR's 33-bit base, on the 90 kHz clock PTS uses (its 27 MHz extension
    /// is below a frame and libvlc drops it too).
    private static func pcrBase(_ b: [UInt8], _ i: Int) -> Int64 {
        Int64(b[i]) << 25 | Int64(b[i + 1]) << 17 | Int64(b[i + 2]) << 9
            | Int64(b[i + 3]) << 1 | Int64(b[i + 4] >> 7)
    }

    // MARK: - MPEG-PS (PLAY-CLOCK-002)

    /// libvlc's PS demuxer takes any system start code at the very start.
    private static func startsProgramStream(_ b: [UInt8]) -> Bool {
        b.count >= 4 && b[0] == 0 && b[1] == 0 && b[2] == 1 && b[3] >= 0xBA
    }

    /// The pair libvlc's PS time is made of: the highest PTS demuxed so far
    /// against the current pack's SCR, at every PES — the median of those
    /// taken after the first second, past the multiplexer's start-up ramp.
    private static func programStream(_ b: [UInt8]) -> StreamClockLead? {
        var scr: Int64?
        var firstSCR: Int64?
        var highestPTS: Int64?
        var samples: [(scr: Int64, lead: Int64)] = []
        var i = 0
        while i + 14 <= b.count {
            guard b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 else { i += 1; continue }
            let id = b[i + 3]
            if id == 0xBA {
                let mpeg2 = b[i + 4] >> 6 == 1
                let value = mpeg2 ? mpeg2SCR(b, i + 4) : timestamp(b, i + 4)
                scr = value
                if firstSCR == nil { firstSCR = value }
                i += mpeg2 ? 14 + Int(b[i + 13] & 0x07) : 12
            } else if id >= 0xBB {
                let end = min(i + 6 + (Int(b[i + 4]) << 8 | Int(b[i + 5])), b.count)
                if let scr, carriesTimestamps(id), let pts = programStreamPTS(b, i, end) {
                    let highest = highestPTS.map { wrapped(pts - $0) > 0 ? pts : $0 } ?? pts
                    highestPTS = highest
                    samples.append((scr, wrapped(highest - scr)))
                }
                i = max(end, i + 6)
            } else {
                i += 4
            }
        }
        guard let firstSCR, !samples.isEmpty else { return nil }
        let settled = samples.filter { wrapped($0.scr - firstSCR) >= 90_000 }.map(\.lead)
        let pool = (settled.count >= 3 ? settled : samples.map(\.lead)).sorted()
        return lead(.mpegps, ticks: pool[pool.count / 2])
    }

    /// Private stream 1 (DVD audio and subpictures), MPEG audio and video, and
    /// the extended stream id: the PES that can carry a PTS.
    private static func carriesTimestamps(_ id: UInt8) -> Bool {
        id == 0xBD || (0xC0...0xEF).contains(id) || id == 0xFD
    }

    /// A PS PES's PTS, from an MPEG-2 header or an MPEG-1 one (stuffing, an
    /// optional STD buffer field, then `0010`/`0011` and the PTS).
    private static func programStreamPTS(_ b: [UInt8], _ i: Int, _ end: Int) -> Int64? {
        var k = i + 6
        guard k < end else { return nil }
        if b[k] & 0xC0 == 0x80 {
            guard k + 8 <= end, b[k + 1] & 0x80 != 0 else { return nil }
            return timestamp(b, k + 3)
        }
        while k < end, b[k] == 0xFF { k += 1 }
        if k < end, b[k] & 0xC0 == 0x40 { k += 2 }
        guard k + 5 <= end, b[k] & 0xE0 == 0x20 else { return nil }
        return timestamp(b, k)
    }

    /// An MPEG-2 pack header's SCR base: 3, 2, 8, 5, 2, 8, 5 bits around the markers.
    private static func mpeg2SCR(_ b: [UInt8], _ i: Int) -> Int64 {
        Int64(b[i] >> 3 & 0x07) << 30 | Int64(b[i] & 0x03) << 28 | Int64(b[i + 1]) << 20
            | Int64(b[i + 2] >> 3) << 15 | Int64(b[i + 2] & 0x03) << 13
            | Int64(b[i + 3]) << 5 | Int64(b[i + 4] >> 3)
    }

    // MARK: - Shared

    /// A PTS, or an MPEG-1 SCR: 33 bits split 3/15/15 around marker bits.
    private static func timestamp(_ b: [UInt8], _ i: Int) -> Int64 {
        Int64(b[i] >> 1 & 0x07) << 30 | Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15
            | Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
    }

    /// The difference of two 33-bit clock values, in −2³²…2³²: a value that
    /// wrapped past 2³³ is still the later one.
    private static func wrapped(_ delta: Int64) -> Int64 {
        let wrap: Int64 = 1 << 33
        let m = (delta % wrap + wrap) % wrap
        return m >= wrap / 2 ? m - wrap : m
    }

    /// 90 kHz ticks to whole milliseconds, rounded, if plausible.
    private static func lead(_ container: Container, ticks: Int64) -> StreamClockLead? {
        let ms = Int((ticks * 1_000 + 45_000) / 90_000)
        return plausibleMs.contains(ms) ? StreamClockLead(container: container, ms: ms) : nil
    }
}

/// impl: PLAY-CLOCK-003 — libvlc's reported time and length, moved onto the
/// picture's clock. `MediaPlayer` owns one per media: every `timeChanged` and
/// `lengthChanged` passes through it, and every seek tells it its target.
struct EngineClock {
    private(set) var lead: StreamClockLead?
    /// The engine's own latest length, so a lead read after it arrived still
    /// corrects it.
    private(set) var engineLengthMs = 0
    /// After a seek: libvlc first echoes the target, then counts up from as
    /// much as a lead below it while the new picture is decoded. The position
    /// does not drop below the target until the clock has passed it.
    private var seekFloorMs: Int?
    /// …nor for longer than libvlc's clock takes to count `holdLimitMs` up from
    /// its lowest report since the seek: a PS seek can land seconds below.
    private var lowestSinceSeekMs = Int.max
    static let holdLimitMs = 2_000

    private var leadMs: Int { lead?.ms ?? 0 }

    mutating func adopt(_ lead: StreamClockLead?) { self.lead = lead }

    /// The target is the picture's time and goes to libvlc unchanged: its seek
    /// lands on the picture, not on its own clock (spec, shared rules).
    mutating func seeked(toMs ms: Int) {
        seekFloorMs = leadMs > 0 ? ms : nil
        lowestSinceSeekMs = .max
    }

    mutating func position(fromEngineMs engineMs: Int) -> Int {
        guard leadMs > 0 else { return engineMs }
        let picture = max(0, engineMs - leadMs)
        guard let floor = seekFloorMs else { return picture }
        lowestSinceSeekMs = min(lowestSinceSeekMs, engineMs)
        guard picture < floor, engineMs - lowestSinceSeekMs <= Self.holdLimitMs else {
            seekFloorMs = nil
            return picture
        }
        return floor
    }

    mutating func length(fromEngineMs engineMs: Int) -> Int {
        engineLengthMs = engineMs
        return lengthMs
    }

    var lengthMs: Int {
        guard let lead, lead.correctsLength, engineLengthMs > 0 else { return engineLengthMs }
        return max(0, engineLengthMs - lead.ms)
    }
}
