import QtQuick
import QtMultimedia
import AraraStyle

// Two players ("decks", like a DJ mixer) so one song can fade into the next.
// `active` is the deck the UI follows (position, duration, state); the other
// one preloads the next song, or plays the tail of the previous one during a
// transition. Volume = user volume × per-track gain × the deck's fade.
Item {
    id: root
    visible: false

    property real volume: 1.0
    readonly property real rate: Prefs.playbackRate
    property var device
    // Gain for a track (ReplayGain or measured loudness); set by Main.
    property var gainFor: function (track) { return 1.0 }
    // "equal" (constant power), "linear", "scurve" or "exp"
    property string curve: "equal"

    property MediaPlayer active: deckA
    readonly property MediaPlayer idle: active === deckA ? deckB : deckA
    readonly property bool transitioning: fader.running
    property MediaPlayer outgoing: null

    signal endOfMedia()
    signal failed(string message)
    signal activeStateChanged()
    signal activeLoaded()
    signal transitionFinished()
    signal rateApplied(real rate)

    // Speed 0.25×–2× on both decks. Set imperatively, not bound: the GStreamer
    // backend (older Qt) drops the speed when a new song loads while the property
    // keeps the old value, so each deck applies it again once its song moves.
    function applyRate() { deckA.applyRate(); deckB.applyRate() }

    // ---------- curves ----------
    // progress p in 0..1 → [outgoing gain, incoming gain]
    function gains(p) {
        p = Math.max(0, Math.min(1, p))
        switch (curve) {
        case "linear": return [1 - p, p]
        case "scurve": { var s = p * p * (3 - 2 * p); return [1 - s, s] }
        // "exp" (DJ): the old song holds, a fast swap in the middle, the new one holds;
        // constant power, so the volume never dips (the old curve left a ~9 dB hole)
        case "exp": { var q = Math.max(0, Math.min(1, (p - 0.3) / 0.4)); q = q * q * (3 - 2 * q); return [Math.cos(q * Math.PI / 2), Math.sin(q * Math.PI / 2)] }
        default: return [Math.cos(p * Math.PI / 2), Math.sin(p * Math.PI / 2)]
        }
    }

    // ---------- commands ----------
    function stopAll() {
        fader.stop(); pauseFade.stop(); swapWatch.stop()
        deckA.stop(); deckB.stop()
        deckA.fade = 1; deckB.fade = 1
        outgoing = null
    }

    // Hard switch: the active deck plays `track` from `startMs`.
    function load(track, startMs, play) {
        finish()
        idle.stop(); idle.track = null
        var d = active
        d.fade = 1
        d.track = track
        d.seekOnLoad = startMs > 0 ? startMs : -1
        var url = urlFor(track)
        if (d.source.toString() === url) d.source = ""   // reload the same song from the top
        d.source = url
        if (play) d.play()
        wantStems(track)
    }

    // Get the idle deck ready with the next song (paused, at its start point).
    function preload(track, startMs) {
        if (transitioning) return
        var d = idle
        var url = urlFor(track)
        wantStems(track)
        if (d.track && d.track.id === track.id && d.source.toString() === url) {
            if (startMs > 0 && Math.abs(d.seekOnLoad - startMs) > 30) d.seekOnLoad = startMs
            return
        }
        d.stop()
        d.fade = 0
        d.track = track
        d.seekOnLoad = startMs > 0 ? startMs : -1
        d.source = url
        // Ask GStreamer to open the stream now; it stays silent (fade 0) until used.
        d.pause()
    }
    function isPreloaded(track) { return !!idle.track && idle.track.id === track.id && idle.source.toString() === urlFor(track) && idle.mediaStatus !== MediaPlayer.InvalidMedia }

    // Fade from the active deck into `track` over `ms` (0 = gapless switch).
    // `cut` stops the old song at once when the fade ends (trimmed silence).
    function crossfade(track, startMs, ms, cut) {
        finish()
        if (!isPreloaded(track)) preload(track, startMs)
        var from = active, to = idle
        outgoing = from
        to.fade = ms > 0 ? 0 : 1
        active = to
        to.play()
        to.applySeek()
        if (ms <= 0) {
            if (cut) from.stop()
            outgoing = null
            from.fade = 1
            transitionFinished()
            return
        }
        fader.duration = Math.max(50, ms / Math.max(0.25, rate))
        fader.cut = cut
        fader.from = 0; fader.to = 1
        fader.start()
    }

    // End a running transition right away (user action during the fade).
    function finish() {
        swapWatch.stop()
        if (!fader.running) return
        fader.stop()
        settle()
    }
    function settle() {
        if (outgoing) { outgoing.stop(); outgoing.fade = 1; outgoing.track = null; outgoing.source = "" }
        outgoing = null
        active.fade = 1
        transitionFinished()
    }

    // Pause / resume with a short fade (0 ms = instant).
    function pause(ms) {
        finish()
        if (ms <= 0 || active.playbackState !== MediaPlayer.PlayingState) { active.pause(); return }
        pauseFade.stop()
        pauseFade.target = active; pauseFade.from = active.fade; pauseFade.to = 0
        pauseFade.duration = ms; pauseFade.pausing = true
        pauseFade.start()
    }
    function resume(ms) {
        pauseFade.stop()
        if (ms <= 0) { active.fade = 1; active.play(); return }
        active.fade = 0
        active.play()
        pauseFade.target = active; pauseFade.from = 0; pauseFade.to = 1
        pauseFade.duration = ms; pauseFade.pausing = false
        pauseFade.start()
    }

    // ---------- karaoke ----------
    // With karaoke on, a deck plays the song's instrumental (made by
    // Library.prepareKaraoke) and a third player, `vocal`, plays the voice
    // alone in step with it at `vocalLevel` (0 = no voice, 1 = the song as
    // recorded). Without the split files yet, the original plays.
    property bool karaoke: false
    property real vocalLevel: 0
    property var stems: ({})            // track id → { inst, voc } file URLs
    signal stemsNeeded(var track)
    function urlFor(track) {
        if (!track) return ""
        var s = karaoke ? stems[track.id] : null
        return s ? s.inst : track.url
    }
    function wantStems(track) { if (karaoke && track && !stems[track.id] && !track.free) stemsNeeded(track) }
    function addStems(id, s) {
        var o = Object.assign({}, stems); o[id] = s; stems = o
        if (!karaoke) return
        if (active.track && active.track.id === id) refreshSource()
        else if (idle.track && idle.track.id === id && !transitioning) preload(idle.track, idle.seekOnLoad)
    }
    onKaraokeChanged: {
        if (karaoke) { wantStems(active.track); if (idle.track) wantStems(idle.track) }
        refreshSource()
        if (idle.track && !transitioning && idle.source.toString() !== urlFor(idle.track)) preload(idle.track, idle.seekOnLoad)
    }
    // Put the active song on the right file (instrumental or original) without
    // stopping: the other deck starts silent at the same spot, then a short fade.
    function refreshSource() {
        var t = active.track
        if (!t || active.source.toString() === "" || active.source.toString() === urlFor(t)) return
        finish()
        if (active.playbackState !== MediaPlayer.PlayingState) {
            var at = active.position
            active.seekOnLoad = at > 0 ? at : -1
            active.source = urlFor(t)
            if (active.playbackState === MediaPlayer.PausedState) active.pause()
            return
        }
        var d = idle
        d.stop()
        d.fade = 0
        d.track = t
        d.source = urlFor(t)
        d.seekOnLoad = active.position + swapLead * Math.max(0.25, rate)
        d.play()
        swapWatch.restart()
    }
    property real swapLead: 180   // ms a new pipeline needs to start; learnt on each swap
    Timer {
        id: swapWatch
        interval: 20; repeat: true
        property int ticks: 0
        onRunningChanged: ticks = 0
        onTriggered: {
            var d = root.idle
            if (++ticks > 150) { stop(); return }   // gave up after 3 s: keep the old one
            if (d.playbackState !== MediaPlayer.PlayingState || d.seekOnLoad > 0 || d.position <= 0) return
            // the new deck is running: learn how far off its start was, then fade
            var diff = d.position - root.active.position
            root.swapLead = Math.max(40, Math.min(600, root.swapLead - diff * 0.7))
            stop()
            var from = root.active
            root.outgoing = from
            root.active = d
            fader.duration = 350
            fader.cut = true
            fader.from = 0; fader.to = 1
            fader.start()
        }
    }

    // The voice: follows the active deck while it plays an instrumental.
    readonly property var activeStems: karaoke && active.track ? stems[active.track.id] || null : null
    readonly property string vocalUrl: activeStems && active.source.toString() === activeStems.inst ? activeStems.voc : ""
    readonly property bool vocalWanted: vocalUrl !== "" && vocalLevel > 0.005 && active.playbackState === MediaPlayer.PlayingState
    onVocalUrlChanged: { vocal.stop(); vocal.source = vocalUrl; vocalSync.sync() }
    onVocalWantedChanged: vocalSync.sync()
    property real vocalLead: 150
    readonly property bool debugKaraoke: Qt.application.arguments.indexOf("--debug-karaoke") >= 0
    MediaPlayer {
        id: vocal
        property real seekOnLoad: -1
        audioOutput: AudioOutput {
            device: root.device
            volume: Math.max(0, Math.min(1, root.volume * root.active.gainSmooth * root.active.fade * root.vocalLevel))
        }
        function applySeek() { if (seekOnLoad >= 0 && seekable) { position = seekOnLoad; seekOnLoad = -1; vocalSync.justSeeked = true } }
        onSeekableChanged: applySeek()
        onMediaStatusChanged: if (mediaStatus === MediaPlayer.LoadedMedia || mediaStatus === MediaPlayer.BufferedMedia) applySeek()
        onPlaybackStateChanged: applySeek()
    }
    Timer {
        id: vocalSync
        interval: 250; repeat: true
        running: root.vocalWanted
        property bool justSeeked: false
        function seekVocal() {
            if (root.debugKaraoke) console.log("karaoke: voice seek, off by", vocal.position - root.active.position, "ms, lead", root.vocalLead)
            vocal.seekOnLoad = root.active.position + root.vocalLead * Math.max(0.25, root.rate)
            vocal.applySeek()
        }
        function sync() {
            if (!root.vocalWanted) { if (vocal.playbackState === MediaPlayer.PlayingState) vocal.pause(); return }
            if (Math.abs(vocal.playbackRate - root.active.playbackRate) > 0.001) vocal.playbackRate = root.active.playbackRate
            if (vocal.playbackState !== MediaPlayer.PlayingState) { vocal.play(); seekVocal(); return }
            if (vocal.seekOnLoad >= 0) return
            var diff = vocal.position - root.active.position
            if (root.debugKaraoke) console.log("karaoke: voice off by", diff, "ms")
            if (justSeeked) {
                // how far the last correction landed from the target: aim better next time
                justSeeked = false
                if (Math.abs(diff) < 400) root.vocalLead = Math.max(0, Math.min(600, root.vocalLead - diff * 0.7))
            }
            if (Math.abs(diff) > 40) seekVocal()
        }
        onTriggered: sync()
    }
    Connections {
        target: root.active
        // a jump (seek, loop, excerpt) moves the voice too
        function onPositionChanged() {
            if (!root.vocalWanted || vocal.seekOnLoad >= 0 || vocal.playbackState !== MediaPlayer.PlayingState) return
            if (Math.abs(vocal.position - root.active.position) > 600) vocalSync.seekVocal()
        }
    }

    NumberAnimation {
        id: fader
        property bool cut: false
        property real p: 0
        target: fader; property: "p"
        easing.type: Easing.Linear
        onPChanged: {
            var g = root.gains(p)
            if (root.outgoing) root.outgoing.fade = g[0]
            root.active.fade = g[1]
        }
        onFinished: root.settle()
    }
    NumberAnimation {
        id: pauseFade
        property bool pausing: false
        property: "fade"
        easing.type: Easing.InOutQuad
        onFinished: if (pausing && target) { target.pause(); target.fade = 1 }
    }

    component Deck: MediaPlayer {
        id: d
        property var track: null
        property real fade: 1
        property real seekOnLoad: -1
        readonly property real gain: root.gainFor(d.track)
        property bool rateDirty: true
        onSourceChanged: rateDirty = true
        // Once the new song is really running (position moves), the pipeline accepts the speed.
        onPositionChanged: if (d.rateDirty && d.position > 0 && d.playbackState === MediaPlayer.PlayingState) { d.rateDirty = false; d.applyRate() }
        function applyRate() {
            var r = Prefs.playbackRate
            if (Math.abs(r - 1) > 0.001 && Math.abs(playbackRate - r) < 0.001) playbackRate = 1
            playbackRate = r
        }
        onPlaybackRateChanged: if (d === root.active) root.rateApplied(playbackRate)
        // Qt 6.10+ (FFmpeg backend) can keep the pitch when the speed changes;
        // older Qt with GStreamer does it on its own (scaletempo).
        Component.onCompleted: {
            if (d.pitchCompensation !== undefined) { d.pitchCompensation = true; Prefs.pitchKept = d.pitchCompensation === true }
            applyRate()
        }
        audioOutput: AudioOutput {
            device: root.device
            volume: Math.max(0, Math.min(1, root.volume * d.gainSmooth * d.fade))
        }
        // Gain changes (loudness measured after the song started) glide instead of jumping.
        property real gainSmooth: gain
        Behavior on gainSmooth { NumberAnimation { duration: 800 } }

        // GStreamer only accepts a seek once the stream is seekable (or playing).
        function applySeek() {
            if (seekOnLoad > 0 && seekable) { position = seekOnLoad; seekOnLoad = -1 }
        }
        onSeekableChanged: applySeek()
        onMediaStatusChanged: {
            if (mediaStatus === MediaPlayer.LoadedMedia || mediaStatus === MediaPlayer.BufferedMedia) applySeek()
            if (d === root.active) {
                if (mediaStatus === MediaPlayer.EndOfMedia) root.endOfMedia()
                if (mediaStatus === MediaPlayer.LoadedMedia) root.activeLoaded()
            } else if (mediaStatus === MediaPlayer.EndOfMedia) {
                // the old song ran out during a gapless switch or a fade
                d.stop()
            }
        }
        onPlaybackStateChanged: {
            applySeek()
            if (d === root.active) root.activeStateChanged()
        }
        onErrorOccurred: (error, message) => {
            if (d === root.active) root.failed(message)
            else { d.track = null }   // preload failed: the normal path will retry and report it
        }
    }
    Deck { id: deckA }
    Deck { id: deckB; fade: 0 }
    onActiveChanged: activeStateChanged()
}
