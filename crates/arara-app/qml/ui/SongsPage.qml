import QtQuick
import AraraStyle
import io.github.arara

// All songs / search results / one category, backed by the Rust TrackModel:
// rows live in Rust and only the visible delegates exist, so 50k+ tracks
// scroll smoothly. Sort orders, search scopes, a drag-able scroll bar and an
// A–Z index make big libraries quick to get around.
Item {
    id: page
    property string query: ""
    // Fixed filter for category pages, e.g. genero:"Rap" or pasta:"/music/x/".
    property string baseFilter: ""
    property string heading: ""
    // Category pages (a year, a genre…) get a big title with play buttons.
    property string bigTitle: ""
    property string kicker: ""
    property string sort: "artist"
    property string scope: "all"
    property bool userSorted: false
    property int playingId: -1
    property bool loaded: false
    property var sections: []
    signal play(var tracks, int index)
    signal menuRequested(var track, real x, real y)
    signal starToggled(var track, bool starred)
    signal saveSmart(string query, string sort)
    // "Você quis dizer…": search this instead.
    signal suggest(string text)
    readonly property string fullQuery: (baseFilter + " " + scoped()).trim()

    readonly property var sortOptions: [
        { k: "", t: "Relevância" }, { k: "artist", t: "Artista" }, { k: "title", t: "Título" },
        { k: "album", t: "Álbum" }, { k: "added", t: "Adicionadas recentemente" }, { k: "year", t: "Ano" },
        { k: "plays", t: "Mais tocadas" }, { k: "duration", t: "Duração" }
    ]
    readonly property var scopes: [
        { k: "all", t: "Tudo" }, { k: "titulo", t: "Título" }, { k: "artista", t: "Artista" },
        { k: "album", t: "Álbum" }, { k: "genero", t: "Gênero" }, { k: "ano", t: "Ano" }, { k: "compositor", t: "Compositor" },
        { k: "letra", t: "Letra" }
    ]
    readonly property bool hasText: query.trim() !== ""
    readonly property string effectiveSort: hasText && !userSorted && (scope === "all" || scope === "letra") ? "" : (sort === "" && !hasText ? "artist" : sort)

    function htmlEscape(t) { return String(t).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;") }
    function sortLabel(k) { var o = sortOptions.find(function (x) { return x.k === k }); return o ? o.t : "" }
    function scoped() {
        var q = query.trim()
        if (q === "" || scope === "all") return q
        if (scope === "ano") return "ano:" + q.replace(/\s+/g, "")
        return scope + ":\"" + q.replace(/"/g, "") + "\""
    }
    function run() {
        model.query((baseFilter + " " + scoped()).trim(), effectiveSort)
        sections = JSON.parse(model.sections())
        loaded = true
        lv.positionViewAtBeginning()
    }
    // Play everything listed, in order or shuffled. Shuffle samples the whole
    // result (not just the first 500 rows), so "all songs" really is random.
    function playAll() { if (model.count > 0) page.play(JSON.parse(model.sliceJson(0, 500)), 0) }
    function playShuffled() { if (model.count > 0) page.play(JSON.parse(model.shuffledJson(500)), 0) }
    function search(q) { query = q; run() }
    function reload() { run() }
    function open(filter, title, s) { baseFilter = filter; heading = title; sort = s || "artist"; userSorted = !!s; scope = "all"; query = ""; run() }
    onVisibleChanged: if (visible && !loaded) reload()

    TrackModel { id: model }

    readonly property int side: Math.max(24, (width - 900) / 2)
    readonly property int rightSide: Math.max(side, fast.width + 16)

    // ---- toolbar ----
    Column {
        id: bar
        anchors { left: parent.left; right: parent.right; top: parent.top; leftMargin: page.side; rightMargin: page.rightSide; topMargin: 14 }
        spacing: 8
        Column {
            visible: page.bigTitle !== ""
            width: parent.width
            spacing: 4
            Text { visible: page.kicker !== ""; text: page.kicker.toUpperCase(); color: Theme.accentFg; font.family: Theme.font; font.pointSize: Theme.fontSize - 2; font.weight: Font.Bold; font.letterSpacing: 0.6 }
            Text { width: parent.width; elide: Text.ElideRight; text: page.bigTitle; color: Theme.fg; font.family: Theme.displayFont; font.pointSize: Theme.titleSize; font.weight: Theme.titleWeight }
            Item { width: 1; height: 8 }
            Row {
                spacing: 8
                visible: model.count > 0
                FlatButton { text: "Reproduzir"; suggested: true; onClicked: page.playAll() }
                FlatButton {
                    visible: model.count > 1; text: "Aleatório"; color: Theme.hover
                    onClicked: page.playShuffled()
                }
            }
            Item { width: 1; height: 6 }
        }
        Item {
            width: parent.width; height: 34
            Text {
                anchors { left: parent.left; verticalCenter: parent.verticalCenter; right: saveBtn.visible ? saveBtn.left : sortBtn.left; rightMargin: 12 }
                elide: Text.ElideRight
                text: (page.bigTitle !== "" ? "" : page.heading !== "" ? page.heading + " · " : page.hasText ? (model.fuzzy ? "Parecidas · " : "Resultados · ") : "Todas as músicas · ")
                      + model.count.toLocaleString(Qt.locale(), "f", 0) + (model.count === 1 ? " música" : " músicas")
                color: Theme.dimFg; font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.DemiBold
            }
            FlatButton {
                id: saveBtn
                anchors { right: sortBtn.left; rightMargin: 4; verticalCenter: parent.verticalCenter }
                visible: page.fullQuery !== ""
                text: page.bigTitle !== "" ? "Salvar como playlist" : "Salvar busca"; color: hovered ? Theme.hover : "transparent"
                onClicked: page.saveSmart(page.fullQuery, page.effectiveSort)
            }
            Rectangle {
                id: sortBtn
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                width: sortRow.implicitWidth + 20; height: 32; radius: Theme.radius
                color: sortMa.pressed ? Theme.pressed : sortMa.containsMouse ? Theme.hover : "transparent"
                Row {
                    id: sortRow
                    anchors.centerIn: parent; spacing: 6
                    Icon { anchors.verticalCenter: parent.verticalCenter; name: "sort"; size: 16 }
                    Text { anchors.verticalCenter: parent.verticalCenter; text: page.sortLabel(page.effectiveSort); color: Theme.fg; font.family: Theme.font; font.pointSize: Theme.fontSize }
                    Icon { anchors.verticalCenter: parent.verticalCenter; name: "pan-down"; size: 12 }
                }
                MouseArea { id: sortMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: sortMenu.openUnder(sortBtn) }
            }
        }
        // Search results and "all songs" get the same play buttons as album
        // and category pages (those show them under the big title).
        Row {
            visible: page.bigTitle === "" && model.count > 0
            spacing: 8
            FlatButton { text: "Reproduzir"; suggested: true; onClicked: page.playAll() }
            FlatButton { visible: model.count > 1; text: "Aleatório"; color: hovered ? Theme.pressed : Theme.hover; onClicked: page.playShuffled() }
        }
        // Nothing matched as typed: say so, and offer the likely spelling.
        Rectangle {
            visible: page.hasText && model.fuzzy && model.count > 0
            width: parent.width; height: fuzzyCol.implicitHeight + 20; radius: Theme.radius
            color: Theme.hover
            Icon { id: fuzzyIcon; anchors { left: parent.left; leftMargin: 12; top: parent.top; topMargin: 12 } name: "search"; size: 16; color: Theme.dimFg }
            Column {
                id: fuzzyCol
                anchors { left: fuzzyIcon.right; leftMargin: 10; right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                spacing: 2
                Text {
                    width: parent.width; wrapMode: Text.Wrap
                    visible: model.suggestion !== ""
                    textFormat: Text.StyledText
                    linkColor: Theme.accentFg
                    text: "Você quis dizer <a href=\"s\"><b>" + page.htmlEscape(model.suggestion) + "</b></a>?"
                    color: Theme.fg; font.family: Theme.font; font.pointSize: Theme.fontSize
                    onLinkActivated: page.suggest(model.suggestion)
                    MouseArea { anchors.fill: parent; acceptedButtons: Qt.NoButton; cursorShape: parent.hoveredLink ? Qt.PointingHandCursor : Qt.ArrowCursor }
                }
                Text {
                    width: parent.width; wrapMode: Text.Wrap; textFormat: Text.PlainText
                    text: "Nada com “" + page.query.trim() + "” exatamente. Mostrando as músicas mais parecidas."
                    color: Theme.dimFg; font.family: Theme.font; font.pointSize: Theme.fontSize - 1
                }
            }
        }
        // Search scopes (AdwToggleGroup-like chips), shown while searching.
        Flow {
            visible: page.hasText
            width: parent.width; spacing: 6
            Repeater {
                model: page.scopes
                Rectangle {
                    required property var modelData
                    readonly property bool on: page.scope === modelData.k
                    width: chip.implicitWidth + 24; height: 30; radius: 15
                    color: on ? Theme.accent : chipMa.containsMouse ? Theme.pressed : Theme.hover
                    Text { id: chip; anchors.centerIn: parent; text: modelData.t; color: parent.on ? "white" : Theme.fg; font.family: Theme.font; font.pointSize: Theme.fontSize - 1; font.weight: Font.DemiBold }
                    MouseArea { id: chipMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { page.scope = modelData.k; page.run() } }
                }
            }
        }
    }
    SortMenu {
        id: sortMenu
        options: page.hasText ? page.sortOptions : page.sortOptions.slice(1)
        current: page.effectiveSort
        onChosen: (k) => { page.sort = k; page.userSorted = k !== ""; page.run() }
    }

    ListView {
        id: lv
        anchors { left: parent.left; right: parent.right; top: bar.bottom; bottom: parent.bottom; topMargin: 8 }
        clip: true
        model: model
        reuseItems: true
        cacheBuffer: 540
        boundsBehavior: Flickable.StopAtBounds
        bottomMargin: 18

        delegate: Item {
            id: d
            required property int index
            required property var trackId
            required property string title
            required property string artist
            required property string album
            required property var albumId
            required property var duration
            required property bool starred
            required property string cover
            required property string coverBig
            required property string url
            required property bool remote
            required property string quality
            required property int explicit
            // Found by the words of its lyrics: the line that matched.
            required property string lyric
            readonly property var track: ({ id: Number(trackId), title: title, artist: artist, album: album,
                                            albumId: Number(albumId) >= 0 ? Number(albumId) : null, duration: Number(duration),
                                            starred: starred, cover: cover, coverBig: coverBig, url: url, remote: remote, quality: quality,
                                            explicit: explicit })
            width: lv.width; height: 54
            readonly property bool first: index === 0
            readonly property bool last: index === model.count - 1
            // One opaque card per row; only the first/last rows round their outer corners.
            Rectangle {
                anchors { fill: parent; leftMargin: page.side; rightMargin: page.rightSide }
                color: Theme.cardBg
                radius: d.first || d.last ? Theme.cardRadius : 0
                Rectangle { visible: d.first && !d.last; anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: Theme.cardRadius; color: Theme.cardBg }
                Rectangle { visible: d.last && !d.first; anchors { left: parent.left; right: parent.right; top: parent.top } height: Theme.cardRadius; color: Theme.cardBg }
                TrackRow {
                    anchors.fill: parent
                    radius: parent.radius
                    track: d.track; number: d.index; showArt: true
                    lyric: d.lyric
                    playing: d.track.id === page.playingId
                    // play from here on (bounded queue, so huge libraries don't build huge queues)
                    onActivated: page.play(JSON.parse(model.sliceJson(d.index, 500)), 0)
                    onMenuRequested: (t, x, y) => page.menuRequested(t, x, y)
                    onStarToggled: (t, s) => { model.setStarredAt(d.index, s); page.starToggled(t, s) }
                }
            }
        }
    }

    FastScroll {
        id: fast
        anchors { right: parent.right; top: lv.top; bottom: lv.bottom; rightMargin: 4 }
        view: lv
        sections: page.sections
        labelAt: function (i) { return model.sectionAt(i) }
    }

    Column {
        anchors.centerIn: parent
        visible: page.loaded && model.count === 0
        spacing: 8
        Icon { anchors.horizontalCenter: parent.horizontalCenter; name: "search"; size: 96; color: Theme.dimFg }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: page.hasText ? "Nenhum resultado" : "Nenhuma música aqui"
            color: Theme.fg; font.family: Theme.font; font.pointSize: Theme.headingSize + 1; font.weight: Theme.headingWeight
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            visible: page.hasText
            text: "Dica: artista:nome, genero:rock, ano:2010-2019, album:nome, letra:\"um trecho\""
            color: Theme.dimFg; font.family: Theme.font; font.pointSize: Theme.fontSize - 1
        }
    }
}
