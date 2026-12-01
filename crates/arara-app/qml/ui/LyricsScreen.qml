import QtQuick
import AraraStyle
import QtQuick.Controls.Basic as QQC

// Karaoke screen: the content area turns into a blurred-cover backdrop with
// a gradient of the cover's colours, the cover and controls on the left and
// big synced lyrics on the right. The sidebar and header stay visible.
Item {
    id: ls
    property var track: null
    property var lyrics: ({ kind: "none" })
    property bool loadingLyrics: false
    property bool playing: false
    property real position: 0
    property real duration: 0
    property bool shuffle: false
    property string repeat: "off"
    property real volume: 1.0
    property string backdrop: ""
    property var colors: []
    signal toggle()
    signal next()
    signal prev()
    signal seek(real ms)
    signal toggleShuffle()
    signal cycleRepeat()
    signal volumeMoved(real v)
    signal close()
    signal goArtist(var track)
    signal goAlbum(var track)
    signal editLyrics()
    signal refetchLyrics()
    signal starToggled(var track, bool starred)
    signal addToPlaylist(var track, real x, real y)
    // Favourite excerpt of this song ({ s, e } in ms, or null) and whether it
    // is playing right now.
    property var excerpt: null
    property bool excerptPlaying: false
    // Tem cifra no Arara Cypher: botão Estudar ao lado do trecho preferido.
    property bool hasSheet: false
    signal study()
    signal excerptSet(var track, real s, real e)
    signal excerptCleared(var track)
    signal playExcerpt()
    // A/B loop: the part repeating now ({ s, e } or null).
    property var loopRange: null
    signal loopSet(real s, real e)
    signal stopLoop()
    signal menuRequested(var track, real x, real y)
    // Play queue, shown in place of the lyrics by the "Fila" button.
    property var queue: []
    property int queueIndex: -1
    property bool autoplay: false
    property bool showQueue: false
    signal jump(int index)
    signal removeAt(int index)
    signal moveItem(int from, int to)
    signal autoplayToggled(bool on)
    onVisibleChanged: if (!visible) { showQueue = false; showMeaning = false }
    // Karaoke: the singer's voice taken out, with its volume on a slider.
    property bool karaoke: false
    property string karaokeState: "off"   // off, preparing, ready, mono, remote, decode
    property real karaokeProgress: 0
    property real vocalLevel: 0
    signal karaokeToggled()
    signal vocalLevelMoved(real v)
    // Genius: what the lyrics mean ({state, about, url, notes:[{fragment, text,
    // verified, lines}]}), shown in place of the lyrics by the "Significado"
    // button; annotated lines get a bubble that opens their note.
    property var genius: ({ state: "off" })
    property bool geniusLoading: false
    property bool showMeaning: false
    property int openNote: -1
    signal refetchGenius()
    signal openGeniusPrefs()
    signal openLink(string url)
    readonly property var notes: genius && genius.state === "ok" && genius.notes ? genius.notes : []
    readonly property bool hasMeaning: notes.length > 0 || (genius && genius.state === "ok" && (genius.about || "") !== "")
    // Note index for each line of the synced lyrics (-1 when none).
    readonly property var noteOf: {
        var n = lyrics.kind === "synced" ? lyrics.lines.length : 0
        if (notes.length === 0 || n === 0) return []
        var out = new Array(n).fill(-1)
        for (var i = 0; i < notes.length; i++) {
            var ls_ = notes[i].lines || []
            for (var j = 0; j < ls_.length; j++) if (ls_[j] < n && out[ls_[j]] < 0) out[ls_[j]] = i
        }
        return out
    }
    // Line being sung now, for lighting up its note in the meaning list.
    readonly property int currentLine: {
        if (lyrics.kind !== "synced") return -1
        var at = position + Prefs.lyricsOffset, c = -1
        for (var i = 0; i < lyrics.lines.length; i++) { if (lyrics.lines[i].t <= at) c = i; else break }
        return c
    }
    readonly property int currentNote: currentLine >= 0 && currentLine < noteOf.length ? noteOf[currentLine] : -1
    onShowMeaningChanged: if (showMeaning) showQueue = false
    onShowQueueChanged: if (showQueue) showMeaning = false
    function openMeaning(n) { openNote = n; showMeaning = true; meaningList.reveal(n) }

    // Marking a new excerpt: "" (off), "start", then "end". A line of the
    // lyrics, or the current position, gives each point.
    property string marking: ""
    // What the marked part is for: "excerpt" (favourite) or "loop".
    property string markPurpose: "excerpt"
    readonly property bool forLoop: markPurpose === "loop"
    property real pendingS: -1
    property real pendingSEnd: -1
    onTrackChanged: { marking = ""; openNote = -1 }
    function startMarking(purpose) { showQueue = false; showMeaning = false; markPurpose = purpose || "excerpt"; pendingS = -1; pendingSEnd = -1; marking = "start" }
    // t: where the picked point starts; e: where its line ends (same as t for
    // the current position).
    function pick(t, e) {
        if (marking === "start") { pendingS = t; pendingSEnd = e; marking = "end"; return }
        if (marking !== "end") return
        var s = pendingS, end = e
        // Picked a line before the start: it becomes the start instead.
        if (t < pendingS) { s = t; end = Math.max(pendingSEnd, e) }
        if (end - s < 1000) end = s + 1000
        marking = ""
        if (forLoop) ls.loopSet(Math.round(s), Math.round(end))
        else ls.excerptSet(ls.track, Math.round(s), Math.round(end))
    }
    function fmt(ms) {
        var t = Math.max(0, Math.round(ms / 1000))
        return Math.floor(t / 60) + ":" + ("0" + (t % 60)).slice(-2)
    }

    readonly property bool wide: width > 760
    // On very wide windows keep cover + lyrics together in the middle.
    readonly property real stage: Math.min(width, 1400)
    readonly property real pad: wide ? (width - stage) / 2 : 0
    clip: true

    // Swallows every click, hover and scroll that no control on this screen
    // takes, so nothing reaches the page hidden underneath (before, a click
    // beside a button opened an album or playlist of that page).
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.AllButtons
        onWheel: (wheel) => wheel.accepted = true
    }

    // ---- backdrop: gradient of the cover's colours + the blurred cover on top ----
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0; color: ls.colors[0] || "#2b3a55" }
            GradientStop { position: 0.55; color: ls.colors[1] || "#1f3b4d" }
            GradientStop { position: 1; color: ls.colors[3] || "#222226" }
        }
    }
    Image {
        anchors.fill: parent
        source: ls.backdrop
        fillMode: Image.PreserveAspectCrop
        smooth: true; asynchronous: true; cache: false
        opacity: 0.55
    }
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0; color: Qt.rgba(0, 0, 0, 0.15) }
            GradientStop { position: 1; color: Qt.rgba(0, 0, 0, 0.45) }
        }
    }

    // ---- left: cover, title, controls ----
    Item {
        id: left
        x: ls.pad
        // Narrow (phone): below the top-right buttons, which used to sit
        // over the cover.
        y: ls.wide ? 0 : 44
        width: ls.wide ? Math.min(500, ls.stage * 0.42) : parent.width
        // Narrow windows: as tall as its content, so the lyrics below never
        // cover the buttons (they used to take the clicks meant for them).
        height: ls.wide ? parent.height : leftCol.implicitHeight + 32
        Column {
            id: leftCol
            anchors.centerIn: parent
            // The loop chip at the bottom grows the column downwards only, so
            // the cover and buttons stay where they were.
            anchors.verticalCenterOffset: ls.wide && loopChip.visible ? (loopChip.height + spacing) / 2 : 0
            width: Math.min(left.width - 64, 380)
            spacing: 14
            MotionCover {
                // Room left for the cover once text and controls are placed
                // (narrow: the top part may take up to 60% of the screen).
                readonly property real room: ls.wide ? ls.height - 330
                    : ls.height * 0.6 - 32 - 44 - titleBlock.height - lsControls.height - btnRow.height - 3 * leftCol.spacing
                visible: ls.wide || room >= 120
                width: Math.max(0, Math.min(parent.width, room)); height: width
                anchors.horizontalCenter: parent.horizontalCenter
                decode: 640
                source: ls.track ? ls.track.coverBig : ""
                albumId: ls.track && ls.track.albumId ? ls.track.albumId : -1
                active: ls.visible
            }
            Column {
                id: titleBlock
                width: parent.width; spacing: 2
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 8
                    // One line that slides when too long, so nothing below moves.
                    MarqueeText {
                        id: lsTitle
                        width: Math.min(implicitWidth, leftCol.width - (lsE.visible ? lsE.width + 8 : 0))
                        text: ls.track ? ls.track.title : ""
                        color: "white"; font.family: Theme.font; font.pointSize: Theme.headingSize + 1; font.weight: Theme.headingWeight
                    }
                    ExplicitBadge { id: lsE; anchors.verticalCenter: lsTitle.verticalCenter; track: ls.track; size: 17; fill: Qt.rgba(1, 1, 1, 0.75); ink: "#2b2b2b" }
                }
                // "Artist — Album": each name is a link to its page, like in the side panel.
                Row {
                    id: links
                    height: sep.implicitHeight
                    readonly property string artist: ls.track ? ls.track.artist || "" : ""
                    readonly property string album: ls.track ? ls.track.album || "" : ""
                    readonly property real room: leftCol.width - (sep.visible ? sep.implicitWidth : 0)
                    anchors.horizontalCenter: parent.horizontalCenter
                    LinkText {
                        id: artistLink
                        text: links.artist
                        width: Math.min(implicitWidth, links.album ? Math.max(links.room / 2, links.room - albumLink.implicitWidth) : links.room)
                        onActivated: ls.goArtist(ls.track)
                    }
                    Text {
                        id: sep
                        visible: links.artist !== "" && links.album !== ""
                        text: " — "
                        color: Qt.rgba(1, 1, 1, 0.75); font.family: Theme.font; font.pointSize: Theme.fontSize + 1
                    }
                    LinkText {
                        id: albumLink
                        text: links.album
                        width: Math.min(implicitWidth, links.room - artistLink.width)
                        onActivated: ls.goAlbum(ls.track)
                    }
                }
            }
            PlayerControls {
                id: lsControls
                width: parent.width
                onDark: true
                playing: ls.playing; position: ls.position; duration: ls.duration
                shuffle: ls.shuffle; repeat: ls.repeat; volume: ls.volume
                onToggle: ls.toggle()
                onNext: ls.next()
                onPrev: ls.prev()
                onSeek: (ms) => ls.seek(ms)
                onToggleShuffle: ls.toggleShuffle()
                onCycleRepeat: ls.cycleRepeat()
                onVolumeMoved: (v) => ls.volumeMoved(v)
            }
            Row {
                id: btnRow
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 10
                visible: ls.track !== null
                FlatButton {
                    icon: ls.track && ls.track.starred ? "star" : "unstar"; circular: true; iconColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: { var s = !ls.track.starred; ls.track.starred = s; ls.starToggled(ls.track, s); ls.trackChanged() }
                }
                // Plays the favourite excerpt (shown once one is marked).
                FlatButton {
                    visible: ls.excerpt !== null
                    icon: ls.excerptPlaying ? "pause" : "excerpt"; circular: true; iconColor: "white"
                    tip: ls.excerpt ? (ls.excerptPlaying ? "Parar o trecho preferido" : "Tocar o trecho preferido (" + ls.fmt(ls.excerpt.s) + " – " + ls.fmt(ls.excerpt.e) + ")") : ""
                    color: ls.excerptPlaying ? Qt.rgba(1, 1, 1, hovered ? 0.4 : 0.32) : hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: ls.playExcerpt()
                }
                FlatButton {
                    visible: ls.hasSheet
                    icon: "study"; circular: true; iconColor: "white"
                    tip: "Estudar: cifra, letra e loop"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: ls.study()
                }
                // Fila: the queue takes the place of the lyrics (click again to go back).
                FlatButton {
                    icon: "queue"; circular: true; iconColor: "white"
                    tip: ls.showQueue ? "Voltar à letra" : "Fila"
                    checked: ls.showQueue
                    color: ls.showQueue ? Qt.rgba(1, 1, 1, hovered ? 0.4 : 0.32) : hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: ls.showQueue = !ls.showQueue
                }
                FlatButton {
                    icon: "mic"; circular: true; iconColor: "white"
                    tip: ls.karaoke ? "Desligar o karaokê" : "Karaokê: tirar a voz do cantor"
                    checked: ls.karaoke
                    color: ls.karaoke ? Qt.rgba(1, 1, 1, hovered ? 0.4 : 0.32) : hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: ls.karaokeToggled()
                }
                FlatButton {
                    id: plBtn
                    icon: "playlist-add"; circular: true; iconColor: "white"
                    tip: "Adicionar a uma playlist"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: { var p = plBtn.mapToItem(null, 0, plBtn.height); ls.addToPlaylist(ls.track, p.x, p.y) }
                }
                FlatButton {
                    id: moreBtn
                    icon: "more"; circular: true; iconColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: { var p = moreBtn.mapToItem(null, 0, moreBtn.height); ls.menuRequested(ls.track, p.x, p.y) }
                }
            }
            // Karaoke on: the voice's volume (or why it can't be taken out).
            Rectangle {
                id: karaokePill
                visible: ls.karaoke && ls.track !== null
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(leftCol.width, 340); height: 40; radius: 20
                color: Qt.rgba(1, 1, 1, 0.16)
                border.color: Qt.rgba(1, 1, 1, 0.25)
                readonly property bool ready: ls.karaokeState === "ready"
                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 14; anchors.rightMargin: 14
                    spacing: 10
                    Icon { anchors.verticalCenter: parent.verticalCenter; name: "mic"; size: 16; color: "white" }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: karaokePill.ready
                        text: "Voz"
                        color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.DemiBold
                    }
                    ThemedSlider {
                        id: vocalSlider
                        visible: karaokePill.ready
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - 16 - 10 - 32 - 10 - 38 - 10
                        onDark: true
                        from: 0; to: 1; stepSize: 0.01
                        value: ls.vocalLevel
                        onMoved: ls.vocalLevelMoved(value)
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: karaokePill.ready
                        width: 38; horizontalAlignment: Text.AlignRight
                        text: Math.round(vocalSlider.value * 100) + "%"
                        color: Qt.rgba(1, 1, 1, 0.85); font.family: Theme.font; font.pointSize: Theme.fontSize
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !karaokePill.ready
                        width: parent.width - 26
                        elide: Text.ElideRight
                        text: ls.karaokeState === "preparing" ? "Tirando a voz… " + Math.round(ls.karaokeProgress * 100) + "%"
                            : ls.karaokeState === "mono" ? "Gravação mono: não dá para tirar a voz"
                            : ls.karaokeState === "remote" ? "Só funciona com músicas do computador"
                            : "Não foi possível ler esta música"
                        color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize
                    }
                }
            }
            // While a part repeats: what it is, and a way out.
            Rectangle {
                id: loopChip
                visible: ls.loopRange !== null
                anchors.horizontalCenter: parent.horizontalCenter
                width: loopRow.implicitWidth + 20; height: 36; radius: 18
                color: Qt.rgba(1, 1, 1, 0.16)
                border.color: Qt.rgba(1, 1, 1, 0.25)
                Row {
                    id: loopRow
                    anchors.centerIn: parent
                    spacing: 8
                    Icon { anchors.verticalCenter: parent.verticalCenter; name: "repeat"; size: 16; color: "white" }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: ls.loopRange ? "Em loop: " + ls.fmt(ls.loopRange.s) + " – " + ls.fmt(ls.loopRange.e) : ""
                        color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.DemiBold
                    }
                    FlatButton {
                        anchors.verticalCenter: parent.verticalCenter
                        size: 26; circular: true; icon: "close"; iconColor: "white"; tip: "Parar o loop"
                        color: hovered ? Qt.rgba(1, 1, 1, 0.25) : "transparent"
                        onClicked: ls.stopLoop()
                    }
                }
            }
        }
    }

    // ---- right: lyrics ----
    LyricsView {
        visible: !ls.showQueue && !ls.showMeaning
        x: ls.wide ? ls.pad + left.width : 0
        y: ls.wide ? 0 : left.y + left.height
        width: ls.wide ? ls.stage - left.width - 24 : parent.width
        height: ls.wide ? parent.height : parent.height - left.y - left.height
        onDark: true
        baseActive: ls.wide ? 30 : 22
        baseLine: ls.wide ? 24 : 18
        lyrics: ls.lyrics
        duration: ls.duration
        loading: ls.loadingLyrics
        position: ls.position
        playing: ls.playing
        onSeek: (ms) => ls.seek(ms)
        onAddLyrics: ls.editLyrics()
        picking: ls.marking !== ""
        markFrom: ls.marking === "end" ? ls.pendingS : ls.marking !== "" ? -1 : ls.loopRange ? ls.loopRange.s : ls.excerpt ? ls.excerpt.s : -1
        markTo: ls.marking !== "" ? -1 : ls.loopRange ? ls.loopRange.e : ls.excerpt ? ls.excerpt.e : -1
        onPicked: (t, e) => ls.pick(t, e)
        noteOf: ls.noteOf
        openNote: ls.openNote
        onNoteClicked: (n) => ls.openMeaning(n)
    }

    // ---- right, instead of the lyrics: the play queue ----
    Item {
        id: queueBox
        visible: ls.showQueue
        x: ls.wide ? ls.pad + left.width : 0
        y: ls.wide ? 56 : left.y + left.height
        width: ls.wide ? ls.stage - left.width - 24 : parent.width
        height: ls.wide ? parent.height - 56 : parent.height - left.y - left.height
        Item {
            id: qHead
            anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: 12; rightMargin: 16 }
            height: 40
            FlatButton {
                id: qBack
                anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                icon: "back"; circular: true; iconColor: "white"; tip: "Voltar à letra"
                onClicked: ls.showQueue = false
            }
            Text {
                anchors { left: qBack.right; leftMargin: 8; verticalCenter: parent.verticalCenter }
                text: "Fila"; color: "white"
                font.family: Theme.displayFont; font.pointSize: Theme.headingSize; font.weight: Theme.headingWeight
            }
            Text {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                text: ls.queue.length + (ls.queue.length === 1 ? " música" : " músicas")
                color: Qt.rgba(1, 1, 1, 0.7); font.family: Theme.font; font.pointSize: Theme.fontSize - 1
            }
        }
        Item {
            id: qAuto
            anchors { left: parent.left; right: parent.right; top: qHead.bottom; leftMargin: 20; rightMargin: 16 }
            height: 56
            Column {
                anchors { left: parent.left; right: qSw.left; rightMargin: 12; verticalCenter: parent.verticalCenter }
                Text { text: "Reprodução automática"; color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.DemiBold }
                Text { width: parent.width; wrapMode: Text.Wrap; text: "Quando a fila acabar, continua com músicas parecidas"; color: Qt.rgba(1, 1, 1, 0.7); font.family: Theme.font; font.pointSize: Theme.fontSize - 2 }
            }
            Toggle {
                id: qSw
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                checked: ls.autoplay
                onToggled: ls.autoplayToggled(!ls.autoplay)
            }
        }
        QueueView {
            anchors { left: parent.left; right: parent.right; top: qAuto.bottom; bottom: parent.bottom }
            side: 8
            onDark: true
            queue: ls.queue
            current: ls.queueIndex
            onJump: (i) => ls.jump(i)
            onRemoveAt: (i) => ls.removeAt(i)
            onMoveItem: (f, t) => ls.moveItem(f, t)
        }
    }

    // ---- right, instead of the lyrics: what the lyrics mean (Genius) ----
    Item {
        id: meaningBox
        visible: ls.showMeaning
        x: ls.wide ? ls.pad + left.width : 0
        y: ls.wide ? 56 : left.y + left.height
        width: ls.wide ? ls.stage - left.width - 24 : parent.width
        height: ls.wide ? parent.height - 56 : parent.height - left.y - left.height
        readonly property string state: ls.geniusLoading ? "loading" : ls.genius && ls.genius.state === "ok" && !ls.hasMeaning ? "none" : (ls.genius ? ls.genius.state : "off")
        Item {
            id: mHead
            anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: 12; rightMargin: 16 }
            height: 40
            FlatButton {
                id: mBack
                anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                icon: "back"; circular: true; iconColor: "white"; tip: "Voltar à letra"
                onClicked: ls.showMeaning = false
            }
            Text {
                anchors { left: mBack.right; leftMargin: 8; verticalCenter: parent.verticalCenter }
                text: "Significado"; color: "white"
                font.family: Theme.displayFont; font.pointSize: Theme.headingSize; font.weight: Theme.headingWeight
            }
            FlatButton {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                visible: meaningBox.state === "ok" && (ls.genius.url || "") !== ""
                text: "Ver no Genius"; textColor: "white"
                color: hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                onClicked: ls.openLink(ls.genius.url)
            }
        }

        // Loading, not connected, nothing found…
        Column {
            visible: meaningBox.state !== "ok"
            anchors { left: parent.left; right: parent.right; top: mHead.bottom; topMargin: 48; leftMargin: 32; rightMargin: 32 }
            spacing: 12
            Icon {
                anchors.horizontalCenter: parent.horizontalCenter
                name: meaningBox.state === "offline" || meaningBox.state === "auth" ? "warning" : "meaning"
                size: 56; color: Qt.rgba(1, 1, 1, 0.8)
            }
            Text {
                width: parent.width; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap
                color: "white"; font.family: Theme.displayFont; font.pointSize: Theme.headingSize; font.weight: Theme.headingWeight
                text: ({ loading: "Procurando no Genius…",
                         notoken: "Conecte o Genius para ver o significado",
                         auth: "O Genius não aceitou a sua chave",
                         offline: "Sem conexão com o Genius",
                         none: "O Genius ainda não explica esta música",
                         off: "Significado das letras desligado" })[meaningBox.state] || ""
            }
            Text {
                width: parent.width; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap
                color: Qt.rgba(1, 1, 1, 0.78); font.family: Theme.font; font.pointSize: Theme.fontSize
                lineHeight: 1.15
                text: ({ notoken: "O Genius pede uma chave gratuita. Entre em genius.com/api-clients, crie um app (qualquer nome serve), clique em “Generate Access Token” e cole a chave nas Preferências, em Letras.",
                         auth: "Confira se a chave colada nas Preferências está completa. Se precisar, gere outra em genius.com/api-clients.",
                         offline: "As explicações aparecem quando a internet voltar. As que você já abriu ficam guardadas.",
                         none: "Ninguém escreveu sobre ela no Genius, ou ela está lá com outro nome.",
                         off: "Ligue em Preferências › Letras." })[meaningBox.state] || ""
            }
            // Why: what was searched and what Genius answered (or the error).
            Text {
                readonly property var g: ls.genius || ({})
                visible: text !== ""
                width: parent.width; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap
                color: Qt.rgba(1, 1, 1, 0.6); font.family: Theme.font; font.pointSize: Theme.fontSize - 1
                text: meaningBox.state === "offline" && g.why ? "Detalhe: " + g.why
                    : meaningBox.state === "none" && g.tried ? "Procurei por “" + g.tried[0] + "”."
                        + (g.seen && g.seen.length ? " O Genius respondeu: " + g.seen.slice(0, 3).join(" · ") : " O Genius não devolveu nenhuma música.")
                    : ""
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 8
                FlatButton {
                    visible: meaningBox.state === "notoken"
                    text: "Criar chave no Genius"; textColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: ls.openLink("https://genius.com/api-clients")
                }
                FlatButton {
                    visible: meaningBox.state === "notoken" || meaningBox.state === "auth" || meaningBox.state === "off"
                    text: "Abrir Preferências"; textColor: "#222226"
                    color: hovered ? "white" : Qt.rgba(1, 1, 1, 0.88)
                    onClicked: ls.openGeniusPrefs()
                }
                FlatButton {
                    visible: meaningBox.state === "offline" || meaningBox.state === "none"
                    text: "Procurar de novo"; textColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.1)
                    onClicked: ls.refetchGenius()
                }
            }
        }

        ListView {
            id: meaningList
            visible: meaningBox.state === "ok"
            anchors { left: parent.left; right: parent.right; top: mHead.bottom; bottom: parent.bottom; topMargin: 8 }
            clip: true
            spacing: 10
            model: ls.notes
            boundsBehavior: Flickable.StopAtBounds
            QQC.ScrollBar.vertical: OverlayScrollBar { onDark: true }
            // n < 1: the top, with "Sobre a música"; else that note at the top.
            // (after a short wait: the list must be laid out first).
            property int pending: -1
            function reveal(n) { pending = n; revealTimer.restart() }
            Timer {
                id: revealTimer
                interval: 60
                onTriggered: {
                    meaningList.forceLayout()
                    if (meaningList.pending < 1) meaningList.positionViewAtBeginning()
                    else meaningList.positionViewAtIndex(meaningList.pending, ListView.Beginning)
                }
            }
            header: Column {
                width: meaningList.width
                spacing: 10
                bottomPadding: 6
                Rectangle {
                    visible: (ls.genius.about || "") !== ""
                    x: 16; width: parent.width - 32
                    height: aboutCol.implicitHeight + 28
                    radius: 14
                    color: Qt.rgba(1, 1, 1, 0.1)
                    Column {
                        id: aboutCol
                        x: 16; y: 14; width: parent.width - 32
                        spacing: 8
                        Text { text: "Sobre a música"; color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize + 1; font.weight: Font.Bold }
                        Text {
                            id: aboutText
                            width: parent.width; wrapMode: Text.Wrap; textFormat: Text.PlainText
                            text: ls.genius.about || ""
                            maximumLineCount: aboutMore.open ? 400 : 7
                            elide: Text.ElideRight
                            lineHeight: 1.15
                            color: Qt.rgba(1, 1, 1, 0.9); font.family: Theme.font; font.pointSize: Theme.fontSize
                        }
                        Text {
                            id: aboutMore
                            property bool open: false
                            visible: aboutText.truncated || open
                            text: open ? "Mostrar menos" : "Ler tudo"
                            color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.DemiBold
                            font.underline: amMa.containsMouse
                            MouseArea { id: amMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: aboutMore.open = !aboutMore.open }
                        }
                    }
                }
                Text {
                    visible: ls.notes.length > 0
                    x: 16; width: parent.width - 32; topPadding: 6
                    text: ls.notes.length === 1 ? "1 trecho explicado" : ls.notes.length + " trechos explicados"
                    color: Qt.rgba(1, 1, 1, 0.7); font.family: Theme.font; font.pointSize: Theme.fontSize - 1; font.weight: Font.DemiBold
                }
            }
            footer: Text {
                width: meaningList.width; height: 56
                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                text: "Explicações escritas pela comunidade do Genius"
                color: Qt.rgba(1, 1, 1, 0.5); font.family: Theme.font; font.pointSize: Theme.fontSize - 2
            }
            delegate: Rectangle {
                id: card
                required property var modelData
                required property int index
                readonly property bool lit: index === ls.openNote || index === ls.currentNote
                readonly property var lines: modelData.lines || []
                x: 16; width: meaningList.width - 32
                height: cardCol.implicitHeight + 28
                radius: 14
                color: lit ? Qt.rgba(1, 1, 1, 0.2) : Qt.rgba(1, 1, 1, 0.08)
                border.color: index === ls.openNote ? Qt.rgba(1, 1, 1, 0.55) : "transparent"
                Behavior on color { ColorAnimation { duration: 250 } }
                Column {
                    id: cardCol
                    x: 16; y: 14; width: parent.width - 32
                    spacing: 10
                    // The annotated part of the lyrics; clicking it plays from there.
                    Item {
                        width: parent.width; height: frag.implicitHeight
                        Rectangle { width: 3; radius: 1.5; height: parent.height; color: Qt.rgba(1, 1, 1, 0.7) }
                        Text {
                            id: frag
                            x: 14; width: parent.width - 14
                            wrapMode: Text.Wrap; textFormat: Text.PlainText
                            text: card.modelData.fragment
                            color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize + 1; font.weight: Font.DemiBold; font.italic: true
                            font.underline: fragMa.containsMouse && fragMa.enabled
                        }
                        MouseArea {
                            id: fragMa
                            anchors.fill: parent
                            enabled: card.lines.length > 0 && ls.lyrics.kind === "synced"
                            hoverEnabled: true; cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: { ls.openNote = card.index; ls.seek(ls.lyrics.lines[card.lines[0]].t) }
                        }
                    }
                    Text {
                        width: parent.width; wrapMode: Text.Wrap; textFormat: Text.PlainText
                        text: card.modelData.text
                        lineHeight: 1.15
                        color: Qt.rgba(1, 1, 1, 0.88); font.family: Theme.font; font.pointSize: Theme.fontSize
                    }
                    Row {
                        spacing: 6
                        visible: card.modelData.verified || !card.modelData.reviewed
                        Icon { anchors.verticalCenter: parent.verticalCenter; name: card.modelData.verified ? "check" : "info"; size: 14; color: Qt.rgba(1, 1, 1, 0.7) }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: card.modelData.verified ? "Explicado pelo próprio artista" : "Ainda não revisado pelo Genius"
                            color: Qt.rgba(1, 1, 1, 0.7); font.family: Theme.font; font.pointSize: Theme.fontSize - 2
                        }
                    }
                }
            }
        }
    }

    // Marking bar: what to do next, over the top of the lyrics.
    Rectangle {
        id: markBar
        visible: ls.marking !== ""
        z: 2
        readonly property real areaX: ls.wide ? ls.pad + left.width : 0
        readonly property real areaW: ls.wide ? ls.stage - left.width - 24 : ls.width
        x: areaX + Math.max(12, (areaW - width) / 2)
        y: ls.wide ? 60 : left.y + left.height + 8
        width: Math.min(areaW - 24, markCol.implicitWidth + 32)
        height: markCol.implicitHeight + 24
        radius: 14
        color: Qt.rgba(0.08, 0.08, 0.09, 0.86)
        border.color: Qt.rgba(1, 1, 1, 0.18)
        Column {
            id: markCol
            anchors.centerIn: parent
            width: parent.width - 32
            spacing: 10
            Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                color: "white"; font.family: Theme.font; font.pointSize: Theme.fontSize + 1; font.weight: Font.DemiBold
                readonly property string what: ls.forLoop ? "o trecho do loop" : "o trecho preferido"
                text: ls.marking === "start"
                    ? (ls.lyrics.kind === "synced" ? "Toque na linha onde " + what + " começa" : "Toque em “Começa aqui” quando " + what + " começar")
                    : (ls.lyrics.kind === "synced" ? "Agora toque na linha onde ele termina" : "Agora toque em “Termina aqui” quando ele acabar")
            }
            Text {
                width: parent.width
                visible: ls.marking === "end"
                horizontalAlignment: Text.AlignHCenter
                color: Qt.rgba(1, 1, 1, 0.75); font.family: Theme.font; font.pointSize: Theme.fontSize
                text: "Começa em " + ls.fmt(ls.pendingS)
            }
            Text {
                width: parent.width
                visible: ls.forLoop && ls.marking === "start"
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                color: Qt.rgba(1, 1, 1, 0.75); font.family: Theme.font; font.pointSize: Theme.fontSize
                text: "Ele vai repetir até você desligar. Para estudar com calma, diminua a velocidade no botão 1×."
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 8
                FlatButton {
                    text: (ls.marking === "start" ? "Começa aqui" : "Termina aqui") + " (" + ls.fmt(ls.position) + ")"
                    textColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.28) : Qt.rgba(1, 1, 1, 0.16)
                    onClicked: ls.pick(ls.position, ls.position)
                }
                FlatButton {
                    visible: ls.forLoop && ls.excerpt !== null && ls.marking === "start"
                    text: "Usar o trecho preferido"; textColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.18) : "transparent"
                    onClicked: { ls.marking = ""; ls.loopSet(ls.excerpt.s, ls.excerpt.e) }
                }
                FlatButton {
                    visible: !ls.forLoop && ls.excerpt !== null && ls.marking === "start"
                    text: "Remover trecho"; textColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.18) : "transparent"
                    onClicked: { ls.marking = ""; ls.excerptCleared(ls.track) }
                }
                FlatButton {
                    text: "Cancelar"; textColor: "white"
                    color: hovered ? Qt.rgba(1, 1, 1, 0.18) : "transparent"
                    onClicked: ls.marking = ""
                }
            }
        }
    }

    Row {
        anchors { right: parent.right; top: parent.top; margins: 12 }
        spacing: 6
        FlatButton {
            icon: "meaning"; circular: true; iconColor: "white"
            tip: ls.showMeaning ? "Voltar à letra" : "Significado da letra (Genius)"
            visible: ls.track !== null && ls.genius.state !== "off"
            checked: ls.showMeaning
            color: checked ? Qt.rgba(1, 1, 1, 0.3) : hovered ? Qt.rgba(1, 1, 1, 0.2) : "transparent"
            onClicked: { ls.showMeaning = !ls.showMeaning; if (ls.showMeaning) meaningList.reveal(ls.currentNote) }
        }
        FlatButton { icon: "refresh"; circular: true; iconColor: "white"; visible: ls.track !== null && !ls.loadingLyrics; onClicked: ls.refetchLyrics() }
        FlatButton {
            icon: "excerpt-mark"; circular: true; iconColor: "white"
            tip: ls.excerpt ? "Marcar o trecho preferido de novo" : "Marcar o trecho preferido"
            visible: ls.track !== null && !ls.track.free
            checked: ls.marking !== ""
            color: checked ? Qt.rgba(1, 1, 1, 0.3) : hovered ? Qt.rgba(1, 1, 1, 0.2) : "transparent"
            onClicked: ls.marking !== "" ? ls.marking = "" : ls.startMarking()
        }
        FlatButton { icon: "edit"; tip: "Editar a letra"; circular: true; iconColor: "white"; visible: ls.track !== null; onClicked: ls.editLyrics() }
        FlatButton { icon: "pan-down"; circular: true; iconColor: "white"; onClicked: ls.close() }
    }

    component LinkText: Text {
        id: lt
        signal activated()
        visible: text !== ""
        elide: Text.ElideRight
        color: Qt.rgba(1, 1, 1, ma.containsMouse ? 1 : 0.75)
        font.family: Theme.font; font.pointSize: Theme.fontSize + 1
        font.underline: ma.containsMouse
        MouseArea {
            id: ma
            anchors.fill: parent
            hoverEnabled: true; cursorShape: Qt.PointingHandCursor
            onClicked: lt.activated()
        }
    }
}
