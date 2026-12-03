// impl: TRACK-001 rules 1-4 · TRACK-003 rules 1-3 — the subtitle and audio
// track lists, rebuilt from ES events.
//
// Rule 1 is the reason this is event-driven rather than a snapshot taken at
// `playing`: MKVs declare subtitle tracks late in the container, so a list read
// once when playback starts is empty on exactly the files that need it.

import Foundation

/// impl: TRACK-001 rule 2 / TRACK-003 rule 2 — a track as the user sees it.
struct MediaTrack: Equatable, Sendable {
    let id: Int32
    let displayName: String
    let language: String?
    let channels: Int
    let isExternal: Bool
    /// impl: PREF-001 rule 6 — libvlc's own strings, kept for the name filter
    /// to match against. `displayName` is the *cooked* name: rule 2 discards a
    /// generic `listName` and falls back to the localised language, so a track
    /// carrying only `lang=fra` is called "French" and the word "forced" that
    /// libvlc did report would be unmatchable without this.
    var searchText: String = ""
    /// impl: PREF-FILTER-003 — libvlc's title untouched (no channel suffix, no
    /// disambiguating index), so an exact match survives TRACK-003 rule 2's naming.
    var rawTitle: String = ""

    /// impl: PREF-FILTER-003 — how well the filter's positive terms match, lower
    /// is better: 0 equals the name or raw title, 1 a whole word, 2 inside a
    /// word, 3 no match. Over `displayName + searchText`, as PREF-001 rule 6 says.
    nonisolated func matchQuality(_ filter: TrackNameFilter) -> Int {
        let text = displayName + " " + searchText
        let names = [displayName, rawTitle].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return filter.include.map { term -> Int in
            if names.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) { return 0 }
            if TrackNameFilter.containsWord(term, in: text) { return 1 }
            return text.localizedCaseInsensitiveContains(term) ? 2 : 3
        }.min() ?? 3
    }

    /// impl: PREF-FILTER-003 rule 1 — a `-term` names this track.
    nonisolated func isExcluded(by filter: TrackNameFilter) -> Bool {
        let text = displayName + " " + searchText
        return filter.exclude.contains { text.localizedCaseInsensitiveContains($0) }
    }

    /// impl: PREF-FILTER-003 rule 3 — libvlc 3 exposes no `forced` flag, so the
    /// name is the only evidence.
    nonisolated var looksForced: Bool {
        TrackNameFilter.looksForced(displayName + " " + searchText)
    }
}

/// impl: PREF-FILTER-001 / PREF-FILTER-003 — the stored filter string, parsed:
/// commas separate literal terms, a leading `-` turns a term into an exclusion.
struct TrackNameFilter: Sendable {
    let include: [String]
    let exclude: [String]

    nonisolated init(_ raw: String) {
        var include: [String] = []
        var exclude: [String] = []
        for piece in raw.split(separator: ",") {
            let term = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if term.hasPrefix("-") {
                let excluded = term.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                if !excluded.isEmpty { exclude.append(excluded) }
            } else if !term.isEmpty {
                include.append(term)
            }
        }
        self.include = include
        self.exclude = exclude
    }

    /// impl: PREF-FILTER-003 rule 3 — asking for a forced track switches the demotion off.
    nonisolated var wantsForced: Bool { include.contains { Self.looksForced($0) } }

    nonisolated private static let forcedWords = ["forced", "forcé", "forcés", "forcée", "forcées"]

    nonisolated static func looksForced(_ text: String) -> Bool {
        forcedWords.contains { containsWord($0, in: text) }
    }

    /// impl: PREF-FILTER-003 rule 2 — `word` occurs with no letter or digit
    /// touching either end. Case-insensitive, literal (no regex).
    nonisolated static func containsWord(_ word: String, in text: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: word, options: [.caseInsensitive], range: searchRange, locale: .current) {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            let touches = { (c: Character?) in c.map { $0.isLetter || $0.isNumber } ?? false }
            if !touches(before) && !touches(after) { return true }
            guard found.lowerBound < text.endIndex else { return false }
            searchRange = text.index(after: found.lowerBound)..<text.endIndex
        }
        return false
    }
}

@MainActor
final class TrackCatalog {
    private let player: MediaPlayer

    private(set) var subtitles: [MediaTrack] = []
    private(set) var audio: [MediaTrack] = []

    /// Set by SubtitleController and AudioTrackController at assembly; called
    /// after every rebuild that actually changed a list.
    var onSubtitlesChanged: (() -> Void)?
    var onAudioChanged: (() -> Void)?

    /// impl: TRACK-001 rule 12 — external tracks are labelled with their file's
    /// stem, which is the only name that distinguishes them from embedded ones.
    /// Recorded by SubtitleController.addExternal, cleared on each new media.
    private var externalStems: [String] = []

    init(player: MediaPlayer) {
        self.player = player
    }

    /// Called only by SubtitleController.addExternal.
    func registerExternal(stem: String) {
        guard !externalStems.contains(stem) else { return }
        externalStems.append(stem)
    }

    /// impl: TRACK-001 rule 6 / TRACK-003 rule 9 — per-media state. Called only
    /// by PlaybackState on a transition into `opening`.
    func resetForNewMedia() {
        externalStems.removeAll()
        subtitles = []
        audio = []
    }

    /// impl: TRACK-001 rule 1 / TRACK-003 rule 1 — called only by PlaybackState
    /// on `ESAdded` / `ESDeleted`.
    func rebuild() {
        let newSubtitles = Self.name(player.subtitleTracks(), externalStems: externalStems)
        if newSubtitles != subtitles {
            subtitles = newSubtitles
            log(.tracksSubtitleListChanged, .info, Self.listPayload(newSubtitles))
            onSubtitlesChanged?()
        }

        let newAudio = Self.name(player.audioTracks(), externalStems: [])
        if newAudio != audio {
            audio = newAudio
            log(.tracksAudioListChanged, .info, Self.listPayload(newAudio))
            onAudioChanged?()
        }
    }

    /// impl: TRACK-001 rule 15 / TRACK-003 rule 10 — the codes as libvlc
    /// reported them, beside the two-letter form they resolve to. A preference
    /// that matches nothing is otherwise unreadable from the trace: the log
    /// listed the tracks, listed the preference, and left the mismatch between
    /// them invisible.
    nonisolated private static func listPayload(_ tracks: [MediaTrack]) -> [String: Any] {
        let ids: [Int] = tracks.map { Int($0.id) }
        let names: [String] = tracks.map(\.displayName)
        let languages: [String] = tracks.map { $0.language ?? "und" }
        let resolved: [String] = tracks.map { alpha2($0.language) ?? "und" }
        return ["count": tracks.count, "ids": ids, "names": names,
                "languages": languages, "alpha2": resolved]
    }

    // MARK: - Naming

    /// impl: TRACK-001 rules 2, 4, 12 · TRACK-003 rules 2-3 — the whole naming
    /// policy, pure and therefore unit-testable without a live libvlc.
    nonisolated static func name(_ raw: [MediaPlayer.RawTrack], externalStems: [String]) -> [MediaTrack] {
        var tracks: [MediaTrack] = raw.enumerated().map { index, track in
            // rule 12 — libvlc names an added slave after its file, so a stem we
            // registered appearing in either name is what identifies it.
            let stem = externalStems.first {
                track.listName.localizedCaseInsensitiveContains($0)
                    || (track.title?.localizedCaseInsensitiveContains($0) ?? false)
            }
            return MediaTrack(
                id: track.id,
                displayName: stem ?? baseName(track, index: index),
                language: track.language,
                channels: track.channels,
                isExternal: stem != nil,
                // impl: PREF-001 rule 6 — libvlc's raw strings, before rule 2's
                // naming policy throws the generic-looking ones away.
                searchText: [track.title, track.listName]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " "),
                rawTitle: track.title ?? "")
        }
        tracks = disambiguate(tracks)
        return tracks
    }

    /// impl: TRACK-001 rule 2 — title, else the localised language name, else
    /// "Track <n>". A bare `spa` is not a useful thing to show a person.
    /// impl: TRACK-003 rule 2 — the channel layout is appended when it is known
    /// and above stereo, because that is the real difference between two
    /// same-language audio tracks.
    nonisolated private static func baseName(_ track: MediaPlayer.RawTrack, index: Int) -> String {
        var name = track.title?.trimmingCharacters(in: .whitespaces)
        if name?.isEmpty ?? true { name = localizedLanguage(track.language) }
        if name?.isEmpty ?? true, !track.listName.isEmpty, !isGenericListName(track.listName) {
            name = track.listName
        }
        var resolved = name?.isEmpty == false ? name! : "Track \(index + 1)"
        if let layout = channelLayout(track.channels) { resolved += " \(layout)" }
        return resolved
    }

    /// libvlc's own fallback names ("Track 1", "Track 1 - [English]") carry no
    /// information our own rule-2 policy has not already produced.
    nonisolated private static func isGenericListName(_ name: String) -> Bool {
        name.range(of: #"^Track \d+"#, options: .regularExpression) != nil
    }

    nonisolated static func localizedLanguage(_ code: String?) -> String? {
        guard let code, !code.isEmpty, code != "und" else { return nil }
        return Locale.current.localizedString(forLanguageCode: code)
    }

    /// impl: TRACK-003 rule 2 — only above stereo; "English 2.0" would be noise.
    nonisolated static func channelLayout(_ channels: Int) -> String? {
        switch channels {
        case 6: "5.1"
        case 7: "6.1"
        case 8: "7.1"
        case let n where n > 2: "\(n).0"
        default: nil
        }
    }

    /// impl: TRACK-001 rule 4 — two English tracks (forced and full) must be
    /// distinguishable, so duplicates gain a trailing index.
    nonisolated static func disambiguate(_ tracks: [MediaTrack]) -> [MediaTrack] {
        var counts: [String: Int] = [:]
        for track in tracks { counts[track.displayName, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return tracks.map { track in
            guard counts[track.displayName, default: 0] > 1 else { return track }
            let ordinal = seen[track.displayName, default: 0] + 1
            seen[track.displayName] = ordinal
            let suffix = ordinal == 1 ? "" : " \(ordinal)"
            return MediaTrack(id: track.id,
                              displayName: track.displayName + suffix,
                              language: track.language,
                              channels: track.channels,
                              isExternal: track.isExternal,
                              searchText: track.searchText,
                              rawTitle: track.rawTitle)
        }
    }

    /// impl: TRACK-001 rule 8 / TRACK-003 rule 6 / PREF-001 rules 4-5, 8 — the
    /// language-preference match both defaults are decided by.
    ///
    /// The preference list is walked **in the user's order**, not the track
    /// order: on a dual-audio film someone whose first language is French must
    /// get French, even though the English stream happens to come first in the
    /// container. Matching by track order picked English here, which is exactly
    /// what TRACK-003-H2 forbids.
    ///
    /// PREF-001 rule 5 — the name filter is a *tie-breaker*, not a requirement.
    /// When no track of the winning language matches it, the first track of that
    /// language is still returned: the filter never skips to the next language
    /// and never lands on Off. A tie-breaker that can lose the tie is a trap.
    ///
    /// Pure on purpose (rule 8): this is what makes TRACK-003-H2 assertable
    /// without editing the machine's Language & Region settings.
    nonisolated static func firstPreferred(in tracks: [MediaTrack],
                                           matching preference: TrackLanguagePreference)
        -> MediaTrack? {
        // impl: PREF-001 rule 3 — an unset list is the system's, not "none".
        let languages = preference.languages.isEmpty
            ? LanguageCode.systemPreferred()
            : preference.languages

        for language in languages {
            let candidates = tracks.filter { alpha2($0.language) == language }
            guard !candidates.isEmpty else { continue }
            // impl: PREF-FILTER-003 — rank, never filter out: rule 5's softness
            // means an excluded or unmatched track still beats the next language.
            // `min(by:)` keeps the first of equals, so track order breaks ties.
            let filter = TrackNameFilter(preference.nameFilter)
            let demoteForced = !filter.wantsForced
            func rank(_ track: MediaTrack) -> (Int, Int, Int) {
                (track.isExcluded(by: filter) ? 1 : 0,
                 track.matchQuality(filter),
                 demoteForced && track.looksForced ? 1 : 0)
            }
            return candidates.min { rank($0) < rank($1) }
        }
        return nil
    }

    /// impl: PREF-001 rule 2 — ISO 639-2/B, the *bibliographic* codes.
    ///
    /// Twenty languages have two three-letter spellings, and Matroska routinely
    /// uses the bibliographic one while Foundation only understands the
    /// terminological one. Without this table `fre` mapped to nothing, so a
    /// French track never matched `fr` and fell to TRACK-001 rule 8's "otherwise
    /// Off" — while Japanese, which has no such pair, matched perfectly on the
    /// same file. That selectivity is what makes the bug read as "the setting
    /// does nothing" instead of as a code-mapping fault.
    nonisolated private static let bibliographicToTerminological = [
        "alb": "sqi", "arm": "hye", "baq": "eus", "bur": "mya", "chi": "zho",
        "cze": "ces", "dut": "nld", "fre": "fra", "geo": "kat", "ger": "deu",
        "gre": "ell", "ice": "isl", "mac": "mkd", "mao": "mri", "may": "msa",
        "per": "fas", "rum": "ron", "slo": "slk", "tib": "bod", "wel": "cym",
    ]

    /// impl: PREF-001 rule 2 — libvlc does not always report a *code*.
    ///
    /// A Matroska track that declares only `LanguageIETF` (the BCP-47 tag) and
    /// no legacy `Language` element comes back from libvlc 3.0.23 as the
    /// language's English **name** — `English`, not `eng`. Measured on the
    /// reported file, whose French tracks carry both elements and report `fre`
    /// while its English ones carry the IETF tag alone: `en` matched nothing and
    /// the audio default fell through to TRACK-003 rule 6's fallback, which is
    /// French on that file. The names are learnt in English, libvlc's own
    /// spelling, and in the running locale, so "Anglais" resolves too.
    ///
    /// Only a whole name resolves: "English Full" is a track *title* and stays
    /// unmatched, because searching titles is the name filter's job (rule 6) and
    /// a language that is also a text search is a different, worse feature.
    nonisolated private static let namesToAlpha2: [String: String] = {
        var map: [String: String] = [:]
        for language in Locale.LanguageCode.isoLanguageCodes {
            guard let two = language.identifier(.alpha2), two.count == 2 else { continue }
            for locale in [Locale(identifier: "en_US"), Locale.current] {
                guard let name = locale.localizedString(forLanguageCode: two)?.lowercased(),
                      !name.isEmpty, map[name] == nil else { continue }
                map[name] = two
            }
        }
        return map
    }()

    /// libvlc reports ISO 639-2 (`eng`); `Locale.preferredLanguages` is 639-1
    /// (`en`). Comparing them without this conversion never matches.
    nonisolated static func alpha2(_ code: String?) -> String? {
        guard let code else { return nil }
        let lowered = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty, lowered != "und" else { return nil }
        if let resolved = resolve(lowered) { return resolved }
        // impl: PREF-001 rule 2 — a tag carrying a region or script subtag
        // (`en-US`, `pt_BR`, `fre-CA`) is still a language: its primary subtag.
        let primary = lowered.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? ""
        guard primary.count != lowered.count else { return nil }
        return resolve(String(primary))
    }

    /// One spelling of a language, in any of the three alphabets libvlc uses:
    /// two-letter, three-letter (either ISO 639-2 variant), or a language name.
    /// Foundation echoes an identifier it does not know, so the result is
    /// accepted only when it really is a two-letter code.
    nonisolated private static func resolve(_ lowered: String) -> String? {
        if lowered.count == 2, lowered.allSatisfy({ $0.isASCII && $0.isLetter }) { return lowered }
        let normalised = bibliographicToTerminological[lowered] ?? lowered
        if let code = Locale.LanguageCode(normalised).identifier(.alpha2), code.count == 2 {
            return code.lowercased()
        }
        return namesToAlpha2[lowered]
    }
}
