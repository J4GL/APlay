// impl: PLAY-CLOCK-001…003 — the picture's clock, decided without libvlc.
//
// Which lead a file's own clocks give, and what a reported time becomes once
// that lead is taken off, are pure functions of bytes and integers. The bytes
// are built here, packet by packet, so each case says exactly which clock sits
// where — a generated fixture would hide that behind an encoder's choices.

#if !STREAM_CLOCK_HARNESS
import XCTest
@testable import Play
#else
import Foundation
#endif

final class StreamClockLeadTests: XCTestCase {

    // MARK: - PLAY-CLOCK-001

    /// impl: PLAY-CLOCK-001
    func testPLAY_CLOCK_001TransportStreamLead() {
        executionTimeAllowance = 10
        let video: UInt8 = 0x1B, audio: UInt8 = 0x0F
        let rows: [(name: String, bytes: [UInt8], expected: Int?)] = [
            ("ffmpeg, B-frames", {
                var ts = TransportStream(packetSize: 188)
                ts.programs(pmtPID: 0x1000, pcrPID: 0x100, streams: [(video, 0x100), (audio, 0x101)])
                ts.pes(pid: 0x100, streamID: 0xE0, pts: ticks(1.4667), pcr: ticks(0.7))
                return ts.finished()
            }(), 767),
            ("M2TS, 192-byte packets", {
                var ts = TransportStream(packetSize: 192)
                ts.programs(pmtPID: 0x100, pcrPID: 0x1011, streams: [(video, 0x1011)])
                ts.pes(pid: 0x1011, streamID: 0xE0, pts: ticks(1.4667), pcr: ticks(0.7))
                return ts.finished()
            }(), 767),
            ("dedicated PCR PID", {
                var ts = TransportStream(packetSize: 188)
                ts.programs(pmtPID: 0x1000, pcrPID: 0x1001, streams: [(video, 0x1011)])
                ts.pcrOnly(pid: 0x1001, pcr: ticks(0.7))
                ts.pes(pid: 0x1011, streamID: 0xE0, pts: ticks(1.4), pcr: nil)
                return ts.finished()
            }(), 700),
            ("audio before video", {
                var ts = TransportStream(packetSize: 188)
                ts.programs(pmtPID: 0x1000, pcrPID: 0x100, streams: [(audio, 0x101), (video, 0x100)])
                ts.pcrOnly(pid: 0x100, pcr: ticks(0.7))
                ts.pes(pid: 0x101, streamID: 0xC0, pts: ticks(1.2), pcr: nil)
                ts.pes(pid: 0x100, streamID: 0xE0, pts: ticks(1.4), pcr: nil)
                return ts.finished()
            }(), 700),
            ("clock wraps", {
                var ts = TransportStream(packetSize: 188)
                ts.programs(pmtPID: 0x1000, pcrPID: 0x100, streams: [(video, 0x100)])
                ts.pcrOnly(pid: 0x100, pcr: (1 << 33) - ticks(0.3))
                ts.pes(pid: 0x100, streamID: 0xE0, pts: ticks(0.4), pcr: nil)
                return ts.finished()
            }(), 700),
            ("no PCR", {
                var ts = TransportStream(packetSize: 188)
                ts.programs(pmtPID: 0x1000, pcrPID: 0x100, streams: [(video, 0x100)])
                ts.pes(pid: 0x100, streamID: 0xE0, pts: ticks(1.4), pcr: nil)
                return ts.finished()
            }(), nil),
            ("picture before the PCR", {
                var ts = TransportStream(packetSize: 188)
                ts.programs(pmtPID: 0x1000, pcrPID: 0x100, streams: [(video, 0x100)])
                ts.pes(pid: 0x100, streamID: 0xE0, pts: ticks(0.7), pcr: ticks(1.4))
                return ts.finished()
            }(), nil),
            ("implausible, over 10 s", {
                var ts = TransportStream(packetSize: 188)
                ts.programs(pmtPID: 0x1000, pcrPID: 0x100, streams: [(video, 0x100)])
                ts.pes(pid: 0x100, streamID: 0xE0, pts: ticks(12), pcr: ticks(0.7))
                return ts.finished()
            }(), nil),
            ("not a TS", mp4Header(), nil),
        ]
        for row in rows {
            let lead = StreamClockLead.parse(Data(row.bytes))
            XCTAssertEqual(lead?.ms, row.expected, "PLAY-CLOCK-001 \(row.name): lead")
            if row.expected != nil {
                XCTAssertEqual(lead?.container, .mpegts, "PLAY-CLOCK-001 \(row.name): container")
                XCTAssertEqual(lead?.correctsLength, true, "PLAY-CLOCK-001 \(row.name): length")
            }
        }
    }

    // MARK: - PLAY-CLOCK-002

    /// impl: PLAY-CLOCK-002
    func testPLAY_CLOCK_002ProgramStreamLead() {
        executionTimeAllowance = 10
        // ffmpeg's ramp: 367 ms, 600 ms, then a steady 767 ms.
        let distances = [0.367, 0.6] + Array(repeating: 0.767, count: 18)
        let rows: [(name: String, bytes: [UInt8], expected: Int?)] = [
            ("MPEG-2, ramp then steady", programStream(mpeg2: true, distances: distances), 767),
            ("MPEG-1 system stream", programStream(mpeg2: false, distances: distances), 767),
            ("clock wraps", programStream(mpeg2: true, distances: distances,
                                          firstSCR: (1 << 33) - ticks(1.0)), 767),
            ("no PES with a PTS", programStream(mpeg2: true, distances: nil), nil),
            ("not a PS", mp4Header(), nil),
        ]
        for row in rows {
            let lead = StreamClockLead.parse(Data(row.bytes))
            XCTAssertEqual(lead?.ms, row.expected, "PLAY-CLOCK-002 \(row.name): lead")
            if row.expected != nil {
                XCTAssertEqual(lead?.container, .mpegps, "PLAY-CLOCK-002 \(row.name): container")
                XCTAssertEqual(lead?.correctsLength, false, "PLAY-CLOCK-002 \(row.name): length")
            }
        }
    }

    // MARK: - PLAY-CLOCK-003

    /// impl: PLAY-CLOCK-003
    func testPLAY_CLOCK_003TimeMovesOntoThePicturesClock() {
        executionTimeAllowance = 10
        var ts = EngineClock()
        ts.adopt(StreamClockLead(container: .mpegts, ms: 767))
        XCTAssertEqual(ts.length(fromEngineMs: 60_667), 59_900, "PLAY-CLOCK-003 TS length")
        XCTAssertEqual(ts.position(fromEngineMs: 210), 0, "PLAY-CLOCK-003 TS before the first picture")
        XCTAssertEqual(ts.position(fromEngineMs: 20_767), 20_000, "PLAY-CLOCK-003 TS position")
        ts.seeked(toMs: 30_000)
        XCTAssertEqual(ts.position(fromEngineMs: 30_000), 30_000, "PLAY-CLOCK-003 TS seek echo")
        XCTAssertEqual(ts.position(fromEngineMs: 30_240), 30_000, "PLAY-CLOCK-003 TS seek held")
        XCTAssertEqual(ts.position(fromEngineMs: 30_800), 30_033, "PLAY-CLOCK-003 TS seek released")
        XCTAssertEqual(ts.position(fromEngineMs: 30_500), 29_733, "PLAY-CLOCK-003 TS no hold left")
        ts.seeked(toMs: 40_000)
        XCTAssertEqual(ts.position(fromEngineMs: 40_000), 40_000, "PLAY-CLOCK-003 far landing, echo")
        XCTAssertEqual(ts.position(fromEngineMs: 32_774), 40_000, "PLAY-CLOCK-003 far landing, held")
        XCTAssertEqual(ts.position(fromEngineMs: 34_700), 40_000, "PLAY-CLOCK-003 far landing, 1 926 ms")
        XCTAssertEqual(ts.position(fromEngineMs: 34_800), 34_033, "PLAY-CLOCK-003 far landing, released")
        XCTAssertEqual(ts.position(fromEngineMs: 35_000), 34_233, "PLAY-CLOCK-003 far landing, no hold left")

        var ps = EngineClock()
        ps.adopt(StreamClockLead(container: .mpegps, ms: 774))
        XCTAssertEqual(ps.length(fromEngineMs: 59_967), 59_967, "PLAY-CLOCK-003 PS length untouched")
        XCTAssertEqual(ps.position(fromEngineMs: 10_774), 10_000, "PLAY-CLOCK-003 PS position")

        var mp4 = EngineClock()
        XCTAssertEqual(mp4.length(fromEngineMs: 60_000), 60_000, "PLAY-CLOCK-003 no lead, length")
        XCTAssertEqual(mp4.position(fromEngineMs: 12_345), 12_345, "PLAY-CLOCK-003 no lead, position")
        mp4.seeked(toMs: 5_000)
        XCTAssertEqual(mp4.position(fromEngineMs: 4_000), 4_000, "PLAY-CLOCK-003 no lead, no hold")

        var late = EngineClock()
        _ = late.length(fromEngineMs: 60_667)
        late.adopt(StreamClockLead(container: .mpegts, ms: 767))
        XCTAssertEqual(late.lengthMs, 59_900, "PLAY-CLOCK-003 lead read after the length")
    }
}

// MARK: - Byte builders

/// Seconds on the 90 kHz clock PCR bases and PTS share.
private func ticks(_ seconds: Double) -> Int64 { Int64((seconds * 90_000).rounded()) }

/// The start of an MP4: a box, not a sync byte or a pack header.
private func mp4Header() -> [UInt8] {
    [0, 0, 0, 0x18] + Array("ftypisom".utf8) + [0, 0, 2, 0] + Array("isomiso2".utf8)
        + Array(repeating: 0, count: 4_096)
}

/// The five bytes of a PTS (or an MPEG-1 SCR): `prefix`, then 33 bits split
/// 3/15/15 with a marker bit after each part.
private func timestamp(_ value: Int64, prefix: UInt8) -> [UInt8] {
    let v = value & ((1 << 33) - 1)
    return [prefix << 4 | UInt8((v >> 29) & 0x0E) | 1, UInt8((v >> 22) & 0xFF),
            UInt8((v >> 14) & 0xFE) | 1, UInt8((v >> 7) & 0xFF), UInt8((v << 1) & 0xFE) | 1]
}

/// MPEG-TS packets, 188 bytes each, behind M2TS's 4-byte arrival stamp when
/// `packetSize` is 192. `finished()` pads with null packets so the stream is as
/// long as a real one's opening.
private struct TransportStream {
    let packetSize: Int
    private var bytes: [UInt8] = []

    init(packetSize: Int) { self.packetSize = packetSize }

    mutating func programs(pmtPID: Int, pcrPID: Int, streams: [(type: UInt8, pid: Int)]) {
        // PAT: program 1 → pmtPID.
        let pat: [UInt8] = [0x00, 0x00, 0xB0, 13, 0x00, 0x01, 0xC1, 0x00, 0x00,
                            0x00, 0x01, 0xE0 | UInt8(pmtPID >> 8), UInt8(pmtPID & 0xFF),
                            0xDE, 0xAD, 0xBE, 0xEF]
        packet(pid: 0, unitStart: true, pcr: nil, payload: pat)
        var loop: [UInt8] = []
        for stream in streams {
            loop += [stream.type, 0xE0 | UInt8(stream.pid >> 8), UInt8(stream.pid & 0xFF), 0xF0, 0x00]
        }
        let length = 9 + loop.count + 4
        let pmt: [UInt8] = [0x00, 0x02, 0xB0, UInt8(length), 0x00, 0x01, 0xC1, 0x00, 0x00,
                            0xE0 | UInt8(pcrPID >> 8), UInt8(pcrPID & 0xFF), 0xF0, 0x00]
            + loop + [0xDE, 0xAD, 0xBE, 0xEF]
        packet(pid: pmtPID, unitStart: true, pcr: nil, payload: pmt)
    }

    mutating func pcrOnly(pid: Int, pcr: Int64) {
        packet(pid: pid, unitStart: false, pcr: pcr, payload: [])
    }

    mutating func pes(pid: Int, streamID: UInt8, pts: Int64, pcr: Int64?) {
        let header: [UInt8] = [0x00, 0x00, 0x01, streamID, 0x00, 0x00, 0x80, 0x80, 0x05]
        packet(pid: pid, unitStart: true, pcr: pcr,
               payload: header + timestamp(pts, prefix: 0x2) + [0x00, 0x00, 0x00, 0x01, 0x09, 0xF0])
    }

    mutating func finished() -> [UInt8] {
        for _ in 0..<8 { packet(pid: 0x1FFF, unitStart: false, pcr: nil, payload: []) }
        return bytes
    }

    private mutating func packet(pid: Int, unitStart: Bool, pcr: Int64?, payload: [UInt8]) {
        var p: [UInt8] = [0x47, (unitStart ? 0x40 : 0) | UInt8(pid >> 8), UInt8(pid & 0xFF), 0]
        var adaptation: [UInt8] = []
        if let pcr {
            let base = pcr & ((1 << 33) - 1)
            adaptation = [0x10, UInt8(base >> 25 & 0xFF), UInt8(base >> 17 & 0xFF),
                          UInt8(base >> 9 & 0xFF), UInt8(base >> 1 & 0xFF),
                          UInt8(base & 1) << 7 | 0x7E, 0x00]
        }
        let control: UInt8 = (pcr != nil ? 0x2 : 0) | (payload.isEmpty && pcr != nil ? 0 : 0x1)
        p[3] = control << 4
        if pcr != nil {
            // An adaptation field alone fills the packet with stuffing.
            let length = payload.isEmpty ? 183 : adaptation.count
            p += [UInt8(length)] + adaptation
            if payload.isEmpty { p += Array(repeating: 0xFF, count: 188 - p.count) }
        }
        p += payload
        p += Array(repeating: 0xFF, count: max(0, 188 - p.count))
        if packetSize == 192 { bytes += [0x00, 0x01, 0x02, 0x03] }
        bytes += p.prefix(188)
    }
}

/// An MPEG program stream: one pack per 100 ms, each followed by a video PES
/// whose PTS sits `distances[k]` seconds after that pack's SCR — or, with
/// `distances` nil, a PES that carries no PTS at all.
private func programStream(mpeg2: Bool, distances: [Double]?, firstSCR: Int64 = 0) -> [UInt8] {
    var bytes: [UInt8] = []
    for k in 0..<20 {
        let scr = (firstSCR + ticks(Double(k) * 0.1)) & ((1 << 33) - 1)
        bytes += [0x00, 0x00, 0x01, 0xBA]
        if mpeg2 {
            let s = scr
            bytes += [0x40 | UInt8((s >> 30) & 7) << 3 | 0x04 | UInt8((s >> 28) & 3),
                      UInt8((s >> 20) & 0xFF),
                      UInt8((s >> 15) & 0x1F) << 3 | 0x04 | UInt8((s >> 13) & 3),
                      UInt8((s >> 5) & 0xFF),
                      UInt8(s & 0x1F) << 3 | 0x04, 0x01,
                      0x01, 0x89, 0xC3, 0xF8]
            if k == 0 {
                // A system header, skipped by its length.
                bytes += [0x00, 0x00, 0x01, 0xBB, 0x00, 0x06, 0x80, 0xC4, 0xE1, 0x04, 0xE1, 0xFF]
            }
        } else {
            bytes += timestamp(scr, prefix: 0x2) + [0x80, 0x1B, 0x83]
        }
        let payload: [UInt8] = [0x00, 0x00, 0x01, 0xB3, 0x14, 0x00, 0xF0, 0x10]
        var pes: [UInt8]
        if let distances {
            let pts = timestamp(scr + ticks(distances[k]), prefix: 0x2)
            pes = mpeg2 ? [0x80, 0x80, 0x05] + pts : pts
        } else {
            pes = mpeg2 ? [0x80, 0x00, 0x00] : [0x0F]
        }
        pes += payload
        bytes += [0x00, 0x00, 0x01, 0xE0, UInt8(pes.count >> 8), UInt8(pes.count & 0xFF)] + pes
    }
    return bytes + [0x00, 0x00, 0x01, 0xB9]
}
