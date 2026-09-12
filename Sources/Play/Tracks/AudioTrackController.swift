// impl: TRACK-003 rules 4-9 — which audio track you listen to.
//
// The only caller of MediaPlayer.setAudioTrack, which is in turn the only caller
// of libvlc_audio_set_track (docs/call-graph.md sole-owner table).

import Foundation

@MainActor
final class AudioTrackController {
    private let player: MediaPlayer
    private let catalog: TrackCatalog

    /// impl: TRACK-003 rule 4 — `nil` is Off: the stream is deselected, which is
    /// not the same thing as mute (PLAY-003 rule 5) and stops the decode.
    private(set) var selectedID: Int32?
    private var userHasChosen = false

    /// impl: TRACK-003 rule 11 — the "nothing matched" decision is logged once
    /// per media item, and again if the track libvlc settled on changes.
    private var noMatchLogged = false

    var onChange: (() -> Void)?

    var tracks: [MediaTrack] { catalog.audio }

    /// impl: PREF-001 rule 4 — the audio language list and its name filter,
    /// separate from the subtitle one (rule 1).
    private let preferences: TrackPreferencesStore

    init(player: MediaPlayer, catalog: TrackCatalog, preferences: TrackPreferencesStore) {
        self.player = player
        self.catalog = catalog
        self.preferences = preferences
    }

    // MARK: - Selection

    /// impl: TRACK-003 rule 5 — applied and confirmed by reading back.
    func select(_ id: Int32?, source: TrackSelectionSource) {
        let target = id ?? -1
        guard player.setAudioTrack(id: target) else {
            log(.tracksAudioSelected, .warn, [
                "trackId": Int(target), "source": source.rawValue, "applied": false,
            ])
            return
        }
        let confirmed = player.audioTrackID
        selectedID = confirmed < 0 ? nil : confirmed
        if source.isUserChoice { userHasChosen = true }

        if selectedID == nil {
            log(.tracksAudioDisabled, .info, ["source": source.rawValue])
        } else {
            log(.tracksAudioSelected, .info, [
                "trackId": Int(confirmed),
                "name": name(of: selectedID),
                "source": source.rawValue,
                "applied": true,
            ])
        }
        onChange?()
    }

    /// impl: TRACK-003 rule 7 — `A` wraps through the real tracks and skips Off
    /// unless Off is the only entry there is. A single-track file therefore
    /// stays audible however many times `A` is pressed.
    func cycle() {
        let ring: [Int32?] = tracks.isEmpty ? [nil] : tracks.map { Optional($0.id) }
        let current = ring.firstIndex(where: { $0 == selectedID })
        let next = ring[((current ?? -1) + 1) % ring.count]
        log(.tracksAudioCycled, .info, [
            "fromTrackId": Int(selectedID ?? -1),
            "toTrackId": Int(next ?? -1),
            "count": ring.count,
        ])
        guard next != selectedID else { return }
        select(next, source: .cycle)
    }

    /// impl: TRACK-003 rule 6 — the preferred language, else the track libvlc
    /// itself had selected (rule 12), else the first one. Unlike subtitles
    /// (TRACK-001 rule 8), falling back to a track at all is right here: a film
    /// with no audio is not a reasonable default.
    /// impl: PREF-001 rule 12 — also called when the preference changes, so a
    /// setting takes effect on the film already playing; `userHasChosen` keeps a
    /// hand-picked track from being overridden.
    func applyDefault() {
        guard !userHasChosen, !tracks.isEmpty else { return }
        let preference = preferences.preference(for: .audio)
        guard let preferred = TrackCatalog.firstPreferred(in: tracks, matching: preference) else {
            keepLibvlcSelection(wanting: preference)
            return
        }
        guard preferred.id != selectedID else { return }
        select(preferred.id, source: .default)
    }

    /// impl: TRACK-003 rules 6, 11, 12 — no preferred language is present, so
    /// libvlc's own selection **stands, untouched**. That is the container's
    /// default-flagged stream, which libvlc 3 exposes no other way
    /// (`libvlc_media_track_t` carries no disposition field), and the only way
    /// to honour the flag is not to overrule it: read back rather than choose.
    ///
    /// It is read back rather than captured up front because libvlc has not
    /// selected anything yet when the first ES list arrives — measured, an early
    /// `libvlc_audio_get_track` returns −1 — which is why rule 12 hangs the
    /// reading off the list settling rather than off a single early moment.
    ///
    /// Rule 11 — the decision is logged even though nothing was applied: "no
    /// language matched, so libvlc's choice stays" is a decision, and audio said
    /// nothing where subtitles said it (TRACK-001 rule 16). That silence is what
    /// made a language resolving to nothing read as a preference never consulted.
    private func keepLibvlcSelection(wanting preference: TrackLanguagePreference) {
        let current = player.audioTrackID
        let kept: Int32? = current < 0 ? nil : current
        let changed = kept != selectedID
        selectedID = kept
        // Nothing to keep yet: libvlc chooses its stream as playback starts, not
        // when the ES list arrives, and "the default is Off" would be a false
        // statement about a file that is about to play audio.
        guard kept != nil || player.isPlaying else { return }
        guard changed || !noMatchLogged else { return }
        noMatchLogged = true

        log(.tracksAudioSelected, .info, [
            "trackId": Int(current),
            "name": name(of: kept),
            "source": TrackSelectionSource.default.rawValue,
            "applied": true,
            "reason": "noLanguageMatch",
            "wanted": preference.languages.isEmpty
                ? LanguageCode.systemPreferred() : preference.languages,
            "offered": tracks.map { TrackCatalog.alpha2($0.language) ?? "und" },
            "fallback": "libvlcSelection",
        ])
        if changed { onChange?() }
    }

    /// impl: TRACK-003 rule 9 — resets per media, and is not persisted across
    /// launches. Called only by PlaybackState on a transition into `opening`.
    func resetForNewMedia() {
        selectedID = nil
        userHasChosen = false
        noMatchLogged = false
    }

    /// Called by TrackCatalog whenever the audio list actually changed.
    func catalogChanged() {
        if let selectedID, !tracks.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
        applyDefault()
        onChange?()
    }

    func name(of id: Int32?) -> String {
        guard let id else { return "Off" }
        return tracks.first { $0.id == id }?.displayName ?? "Track \(id)"
    }
}
