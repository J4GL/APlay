// impl: PREF-FILTER-001 — the shared audio/subtitle matcher, using production sources.
#if !TRACK_FILTER_HARNESS
import XCTest
@testable import Play
#endif

final class TrackNameFilterTests: XCTestCase {
    // impl: PREF-FILTER-001 — one parameterized test; case names identify failures.
    func testPREF_FILTER_001AnyTermMatchesWithinWinningLanguage() {
        executionTimeAllowance = 10
        let tracks = [
            MediaTrack(id: 1, displayName: "French", language: "fra", channels: 2, isExternal: false),
            MediaTrack(id: 2, displayName: "French SDH", language: "fra", channels: 2, isExternal: false),
            MediaTrack(id: 3, displayName: "French Full", language: "fra", channels: 2, isExternal: false),
            MediaTrack(id: 4, displayName: "English forced", language: "eng", channels: 2, isExternal: false),
        ]
        let cases: [(name: String, filter: String, expected: Int32)] = [
            ("first term matches", "SDH, missing", 2),
            ("second term matches", "missing, Full", 3),
            ("third term matches", "missing, absent, Full", 3),
            ("track order beats term order", "Full, SDH", 2),
            ("reversed term order", "SDH, Full", 2),
            ("spaces and case", "  full , sDh  ", 2),
            ("empty terms ignored", ", , Full, ,", 3),
            ("repeated terms", "Full, Full", 3),
            ("single-term compatibility", "Full", 3),
            ("no match keeps language", "missing, forced", 1),
            ("empty list", "", 1),
            ("whitespace only", "  \n ", 1),
            ("separators only", ", , ,", 1),
            ("literal regex characters", "Full.*, SDH$", 1),
        ]
        for item in cases {
            let preference = TrackLanguagePreference(languages: ["fr", "en"], nameFilter: item.filter)
            XCTAssertEqual(TrackCatalog.firstPreferred(in: tracks, matching: preference)?.id,
                           item.expected, "PREF-FILTER-001: \(item.name)")
        }

        // impl: PREF-FILTER-001 — raw libvlc descriptions are searched too.
        let rawTracks = [tracks[0], MediaTrack(id: 2, displayName: "French 2", language: "fra",
                                             channels: 2, isExternal: false, searchText: "[Forced]")]
        XCTAssertEqual(TrackCatalog.firstPreferred(in: rawTracks, matching:
            TrackLanguagePreference(languages: ["fr"], nameFilter: "missing, fOrCeD"))?.id,
                       2, "PREF-FILTER-001: raw metadata")
        XCTAssertEqual(TrackCatalog.firstPreferred(in: [tracks[3]], matching:
            TrackLanguagePreference(languages: ["fr"], nameFilter: "Full, forced"))?.id,
                       nil, "PREF-FILTER-001: absent language retains controller fallback")
    }
    // impl: PREF-FILTER-003 — ranking: exclusion, then match quality, then forced last.
    func testPREF_FILTER_003BestMatchWinsForcedLastMinusExcludes() {
        executionTimeAllowance = 10
        func track(_ id: Int32, _ name: String, _ language: String = "fre",
                   title: String? = nil) -> MediaTrack {
            MediaTrack(id: id, displayName: name, language: language, channels: 2,
                       isExternal: false, searchText: title ?? name, rawTitle: title ?? name)
        }
        let jackal = [track(1, "VFF Forced"), track(2, "VFF"), track(3, "SDH", "eng")]
        let cases: [(name: String, tracks: [MediaTrack], filter: String, expected: Int32)] = [
            ("exact name beats whole word", jackal, "VFF", 2),
            ("no filter passes over forced", jackal, "", 2),
            ("asking for forced gets it", jackal, "forced", 1),
            ("exclusion", jackal, "-forced", 2),
            ("term plus exclusion", jackal, "VFF, -forced", 2),
            ("exact long name", jackal, "VFF Forced", 1),
            ("bare dash ignored", jackal, "-, ", 2),
            ("order swapped still exact", [track(1, "VFF"), track(2, "VFF Forced")], "VFF", 1),
            ("whole word beats inside a word", [track(1, "VFQ"), track(2, "VF Full")], "VF", 2),
            ("French forced word", [track(1, "VF Forcés"), track(2, "VF Complets")], "", 2),
            ("exclusion never loses the language", [track(1, "VFF Forced"), track(3, "SDH", "eng")],
             "-forced", 1),
            ("raw title is exact despite suffix",
             [track(1, "VFF Forced 5.1", title: "VFF Forced"), track(2, "VFF 5.1", title: "VFF")],
             "VFF", 2),
            ("exclusion, case-insensitive", [track(1, "VFF SDH"), track(2, "VFF")], "-sdh", 2),
        ]
        for item in cases {
            let preference = TrackLanguagePreference(languages: ["fr", "en"], nameFilter: item.filter)
            XCTAssertEqual(TrackCatalog.firstPreferred(in: item.tracks, matching: preference)?.id,
                           item.expected, "PREF-FILTER-003: \(item.name)")
        }
    }
}
