import QtQuick
import QtQuick.Controls
import AraraStyle
import QtQuick.Controls.Basic as QQC

// Lyrics editor in two steps:
//  1. "Texto": paste or type the lyrics, one line per sung line.
//  2. "Sincronizar": play the song and press Enter at the start of each line
//     (Backspace undoes, ← goes back 5 s). Click a line's time to re-stamp it.
//     "Mover a letra inteira" shifts every stamped line earlier/later at once
//     (− / + keys too), for lyrics that are all a bit ahead or behind.
// Saving stores the LRC in the library (and optionally as song.lrc next to the
// file); "Enviar ao LRCLIB" shares it so other players get it too.
Rectangle {
    id: ed
    property var track: null
    property real position: 0
    property bool playing: false
    property string step: "text"
    property var lines: []      // [{ text, t }]  t = -1 when not stamped
    property int cursor: 0
    property bool saved: false
    property bool publishing: false
    property bool saveBeside: true
    // whole-lyrics shift: lines as they were before the first shift, and the total
    // applied on top (kept separately so going back past 0 s loses nothing)
    property var shiftBase: null
    property int shiftTotal: 0
    property real shiftStep: 0.5        // seconds per − / + press      // Preferences › Letras › "Salvar ao lado das músicas"
    signal seek(real ms)
    signal togglePlay()
    signal save(string text, bool synced, bool sidecar)
    signal publish()
    signal close()

    color: Theme.windowBg
    focus: visible

    // timings that aren't a sung line: empty LRC lines (instrumental breaks)
    property var gaps: []
    property var gapsBase: null
    property int estimated: 0           // lines saved with an estimated time (last save)

    function openWith(t, lyrics) {
        track = t; saved = false; publishing = false; step = "text"; cursor = 0
        shiftBase = null; shiftTotal = 0; gapsBase = null; estimated = 0
        sidecar.checked = saveBeside
        if (lyrics && lyrics.kind === "synced") {
            // word timings (karaoke LRC) are kept relative to the line start, so
            // shifting or re-stamping a line moves its words along with it
            lines = lyrics.lines.filter(function (l) { return l.text !== "" }).map(function (l) {
                return { text: l.text, t: l.t, w: (l.w || []).map(function (w) { return [w[0] - l.t, w[1] - l.t, w[2]] }) }
            })
            gaps = lyrics.lines.filter(function (l) { return l.text === "" && l.t > 0 }).map(function (l) { return l.t })
            editor.text = lines.map(function (l) { return l.text }).join("\n")
        } else {
            editor.text = lyrics && lyrics.kind === "plain" ? lyrics.text : ""
            lines = []; gaps = []
        }
        visible = true
        editor.forceActiveFocus()
    }
    // the lines typed in step 1, each keeping the time it had. Repeated lines
    // (a chorus) are matched in order, so every repetition keeps its own time.
    function linesFromText() {
        var old = {}
        lines.forEach(function (l) { (old[l.text] = old[l.text] || []).push(l) })
        return editor.text.split("\n").map(function (s) { return s.trim() }).filter(function (s) { return s !== "" })
            .map(function (s) {
                var o = old[s] && old[s].length ? old[s].shift() : null
                return o ? { text: s, t: o.t, w: o.w || [] } : { text: s, t: -1, w: [] }
            })
    }
    function toSync() {
        if (step !== "sync") lines = linesFromText()
        cursor = Math.max(0, lines.findIndex(function (l) { return l.t < 0 }))
        shiftBase = null; shiftTotal = 0; gapsBase = null
        step = "sync"
        ed.forceActiveFocus()
    }
    // move every stamped line by ms (negative = earlier); lines can't go below 0 s
    function shiftAll(ms) {
        if (!lines.some(function (l) { return l.t >= 0 })) return
        if (!shiftBase) {
            shiftBase = lines.map(function (l) { return { text: l.text, t: l.t, w: l.w || [] } }); shiftTotal = 0
            gapsBase = gaps.slice()
        }
        shiftTotal += Math.round(ms)
        var d = shiftTotal
        lines = shiftBase.map(function (l) { return { text: l.text, t: l.t < 0 ? -1 : Math.max(0, l.t + d), w: l.w } })
        gaps = gapsBase.map(function (g) { return Math.max(0, g + d) })
        saved = false
    }
    function resetShift() {
        if (!shiftBase) return
        lines = shiftBase; shiftBase = null; shiftTotal = 0
        if (gapsBase) gaps = gapsBase
        gapsBase = null
    }
    // a manual stamp/undo starts from the shifted times
    function keepShift() { shiftBase = null; shiftTotal = 0; gapsBase = null }
    function fmtShift(ms) {
        return (ms > 0 ? "+" : ms < 0 ? "−" : "") + (Math.abs(ms) / 1000).toFixed(2).replace(".", ",") + " s"
    }
    function mark() {
        if (cursor >= lines.length) return
        keepShift()
        var l = lines.slice(); l[cursor] = { text: l[cursor].text, t: Math.round(position), w: l[cursor].w || [] }; lines = l
        cursor++; list.positionViewAtIndex(Math.min(cursor, lines.length - 1), ListView.Center)
    }
    function undo() {
        if (cursor <= 0) return
        keepShift()
        cursor--
        var l = lines.slice(); l[cursor] = { text: l[cursor].text, t: -1, w: l[cursor].w || [] }; lines = l
        seek(Math.max(0, cursor > 0 ? lines[cursor - 1].t : 0))
    }
    readonly property bool allStamped: lines.length > 0 && lines.every(function (l) { return l.t >= 0 })
    function fmt(ms) {
        if (ms < 0) return "--:--.--"
        var s = Math.floor(ms / 1000), cs = Math.floor((ms % 1000) / 10)
        return ("0" + Math.floor(s / 60)).slice(-2) + ":" + ("0" + s % 60).slice(-2) + "." + ("0" + cs).slice(-2)
    }
    // every line with a time: unstamped ones get one estimated between their
    // neighbours, so a half-synced lyric is never saved as plain text
    function timed(src) {
        var out = src.map(function (l) { return { text: l.text, t: l.t, w: l.w || [] } })
        var n = out.length, i = 0
        while (i < n) {
            if (out[i].t >= 0) { i++; continue }
            var j = i; while (j < n && out[j].t < 0) j++
            var a = i > 0 ? out[i - 1].t : 0
            var b = j < n ? out[j].t : -1
            var stepMs = b >= 0 ? (b - a) / (j - i + 1) : 3000
            for (var k = i; k < j; k++) out[k].t = Math.round(a + stepMs * (k - i + 1))
            i = j
        }
        return out
    }
    function lrcLine(l) {
        if (!l.w || !l.w.length) return "[" + fmt(l.t) + "]" + l.text
        var s = "[" + fmt(l.t) + "]"
        l.w.forEach(function (w) { s += "<" + fmt(Math.max(0, l.t + w[0])) + ">" + w[2] })
        var last = l.w[l.w.length - 1]
        if (last[1] > last[0]) s += "<" + fmt(Math.max(0, l.t + last[1])) + ">"
        return s
    }
    function lrc(src) {
        var all = (src || lines).map(function (l) { return { t: l.t, s: lrcLine(l) } })
            .concat(gaps.map(function (g) { return { t: g, s: "[" + fmt(g) + "]" } }))
        all.sort(function (a, b) { return a.t - b.t })
        return all.map(function (x) { return x.s }).join("\n") + "\n"
    }
    function doSave() {
        var src = step === "sync" ? lines : linesFromText()
        if (src.some(function (l) { return l.t >= 0 })) {
            estimated = src.filter(function (l) { return l.t < 0 }).length
            save(lrc(timed(src)), true, sidecar.checked)
        } else {
            estimated = 0
            save(step === "sync" ? src.map(function (l) { return l.text }).join("\n") : editor.text, false, sidecar.checked)
        }
        if (step !== "sync") lines = src
        saved = true
    }

    Keys.onPressed: (e) => {
        if (step !== "sync") return
        if (e.key === Qt.Key_Return || e.key === Qt.Key_Enter) { mark(); e.accepted = true }
        else if (e.key === Qt.Key_Backspace) { undo(); e.accepted = true }
        else if (e.key === Qt.Key_Left) { seek(Math.max(0, position - 5000)); e.accepted = true }
        else if (e.key === Qt.Key_Space) { togglePlay(); e.accepted = true }
        else if (e.key === Qt.Key_Minus) { shiftAll(-shiftStep * 1000); e.accepted = true }
        else if (e.key === Qt.Key_Plus || e.key === Qt.Key_Equal) { shiftAll(shiftStep * 1000); e.accepted = true }
    }

    HeaderBar {
        id: head
        anchors { left: parent.left; right: parent.right; top: parent.top }
        title: "Editar letra"
        subtitle: ed.track ? ed.track.title + " — " + ed.track.artist : ""
        showControls: false
        leading: [ FlatButton { text: "Cancelar"; onClicked: ed.close() } ]
        trailing: [ FlatButton { text: "Salvar"; suggested: true; onClicked: ed.doSave() } ]
    }

    // step switcher
    Rectangle {
        id: switcher
        anchors { horizontalCenter: parent.horizontalCenter; top: head.bottom; topMargin: 14 }
        width: 280; height: 34; radius: Theme.radius; color: Theme.hover
        Row {
            anchors.fill: parent; anchors.margins: 3
            Repeater {
                model: [{ k: "text", t: "1. Texto" }, { k: "sync", t: "2. Sincronizar" }]
                Rectangle {
                    required property var modelData
                    width: (switcher.width - 6) / 2; height: switcher.height - 6; radius: Theme.radius - 2
                    color: ed.step === modelData.k ? (Theme.dark ? Qt.rgba(1, 1, 1, 0.15) : "#ffffff") : "transparent"
                    Text { anchors.centerIn: parent; text: modelData.t; color: Theme.fg; font.family: Theme.font; font.pointSize: Theme.fontSize; font.weight: Font.DemiBold }
                    MouseArea { anchors.fill: parent; onClicked: modelData.k === "sync" ? ed.toSync() : (ed.step = "text") }
                }
            }
        }
    }

    // ---- step 1: text ----
    Rectangle {
        visible: ed.step === "text"
        anchors { left: parent.left; right: parent.right; top: switcher.bottom; bottom: footer.top; margins: 24 }
        anchors.leftMargin: Math.max(24, (parent.width - 760) / 2); anchors.rightMargin: anchors.leftMargin
        radius: Theme.cardRadius; color: Theme.cardBg
        border.color: editor.activeFocus ? Theme.accent : Theme.border; border.width: editor.activeFocus ? 2 : 1
        Flickable {
            QQC.ScrollBar.vertical: OverlayScrollBar {}
            id: flick
            anchors.fill: parent; anchors.margins: 14
            contentHeight: editor.implicitHeight
            clip: true
            TextArea.flickable: TextArea {
                id: editor
                wrapMode: TextEdit.Wrap
                color: Theme.fg; selectionColor: Theme.accent; selectedTextColor: "white"
                font.family: Theme.font; font.pointSize: 14
                placeholderText: "Cole ou digite a letra aqui, uma linha por verso…"
                placeholderTextColor: Theme.dimFg
                background: null
            }
        }
    }

    // ---- step 2: sync ----
    ListView {
        QQC.ScrollBar.vertical: OverlayScrollBar {}
        id: list
        visible: ed.step === "sync"
        anchors { left: parent.left; right: parent.right; top: switcher.bottom; bottom: syncBar.top; topMargin: 12 }
        anchors.leftMargin: Math.max(24, (parent.width - 760) / 2); anchors.rightMargin: anchors.leftMargin
        clip: true
        model: ed.lines
        spacing: 2
        delegate: Rectangle {
            required property var modelData
            required property int index
            width: list.width; height: 44; radius: Theme.radius
            color: index === ed.cursor ? Theme.selected : "transparent"
            Rectangle {
                id: stamp
                anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                width: 92; height: 28; radius: Theme.radius
                color: sm.containsMouse ? Theme.hover : "transparent"
                Text {
                    anchors.centerIn: parent
                    text: ed.fmt(modelData.t)
                    color: modelData.t >= 0 ? Theme.accentFg : Theme.dimFg
                    font.family: "monospace"; font.pointSize: Theme.fontSize
                }
                // click the time: jump there; double-click: re-stamp from here
                MouseArea {
                    id: sm; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: if (modelData.t >= 0) ed.seek(modelData.t)
                    onDoubleClicked: { ed.keepShift(); ed.cursor = index; ed.forceActiveFocus() }
                }
            }
            Text {
                anchors { left: stamp.right; leftMargin: 12; right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                text: modelData.text; elide: Text.ElideRight
                color: index === ed.cursor ? Theme.fg : (modelData.t >= 0 ? Theme.fg : Theme.dimFg)
                font.family: Theme.font; font.pointSize: index === ed.cursor ? 15 : 13
                font.weight: index === ed.cursor ? Font.Bold : Font.Normal
            }
        }
    }
    Rectangle {
        id: syncBar
        visible: ed.step === "sync"
        anchors { left: parent.left; right: parent.right; bottom: footer.top }
        height: visible ? 108 : 0; color: "transparent"
        Row {
            anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: 10 }
            spacing: 10
            FlatButton { icon: "undo"; circular: true; onClicked: ed.undo() }
            FlatButton { icon: ed.playing ? "pause" : "play"; circular: true; size: 40; onClicked: ed.togglePlay() }
            FlatButton {
                text: ed.cursor < ed.lines.length ? "Marcar linha  ⏎" : "Tudo marcado"
                suggested: ed.cursor < ed.lines.length
                onClicked: ed.mark()
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: ed.fmt(ed.position) + "   ·   " + ed.lines.filter(function (l) { return l.t >= 0 }).length + "/" + ed.lines.length
                color: Theme.dimFg; font.family: "monospace"; font.pointSize: Theme.fontSize
            }
        }
        // whole-lyrics shift: [−] [0,5 s] [+]   total   Desfazer
        Row {
            id: shiftRow
            anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 10 }
            spacing: 8
            readonly property bool any: ed.lines.some(function (l) { return l.t >= 0 })
            opacity: any ? 1 : 0.45
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "Mover a letra inteira"
                color: Theme.fg; font.family: Theme.font; font.pointSize: Theme.fontSize
            }
            FlatButton {
                text: "− Adiantar"; color: Theme.hover; size: 30
                tip: "Mostra todas as linhas " + ed.fmtShift(ed.shiftStep * 1000).replace("+", "") + " mais cedo (tecla −)"
                onClicked: { ed.shiftAll(-ed.shiftStep * 1000); ed.forceActiveFocus() }
            }
            Rectangle {
                width: 74; height: 30; radius: Theme.radius; anchors.verticalCenter: parent.verticalCenter
                color: Theme.cardBg
                border.color: stepIn.activeFocus ? Theme.accent : Theme.border; border.width: stepIn.activeFocus ? 2 : 1
                TextInput {
                    id: stepIn
                    anchors { left: parent.left; leftMargin: 10; verticalCenter: parent.verticalCenter }
                    width: 36
                    horizontalAlignment: TextInput.AlignRight
                    text: ed.shiftStep.toFixed(Math.round(ed.shiftStep * 100) % 10 ? 2 : 1).replace(".", ",")
                    color: Theme.fg; selectionColor: Theme.accent; selectedTextColor: "white"
                    font.family: "monospace"; font.pointSize: Theme.fontSize
                    selectByMouse: true
                    validator: RegularExpressionValidator { regularExpression: /^\d{0,2}([.,]\d{0,2})?$/ }
                    function apply() {
                        var v = parseFloat(text.replace(",", "."))
                        if (v > 0) ed.shiftStep = Math.min(60, v)
                        text = Qt.binding(function () { return ed.shiftStep.toFixed(Math.round(ed.shiftStep * 100) % 10 ? 2 : 1).replace(".", ",") })
                    }
                    onEditingFinished: apply()
                    Keys.onReturnPressed: { apply(); ed.forceActiveFocus() }
                    Keys.onEnterPressed: { apply(); ed.forceActiveFocus() }
                }
                Text {
                    anchors { right: parent.right; rightMargin: 10; verticalCenter: parent.verticalCenter }
                    text: "s"; color: Theme.dimFg; font.family: "monospace"; font.pointSize: Theme.fontSize
                }
            }
            FlatButton {
                text: "Atrasar +"; color: Theme.hover; size: 30
                tip: "Mostra todas as linhas " + ed.fmtShift(ed.shiftStep * 1000).replace("+", "") + " mais tarde (tecla +)"
                onClicked: { ed.shiftAll(ed.shiftStep * 1000); ed.forceActiveFocus() }
            }
            // always laid out (just faded) so the buttons never move between clicks
            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: 86; horizontalAlignment: Text.AlignRight
                opacity: ed.shiftBase !== null ? 1 : 0
                text: ed.fmtShift(ed.shiftTotal)
                color: Theme.accentFg; font.family: "monospace"; font.pointSize: Theme.fontSize
                font.weight: Font.DemiBold
            }
            FlatButton {
                opacity: ed.shiftBase !== null ? 1 : 0
                enabled: ed.shiftBase !== null
                text: "Desfazer"; size: 30
                tip: "Volta os tempos para como estavam"
                onClicked: { ed.resetShift(); ed.forceActiveFocus() }
            }
        }
    }

    // ---- footer ----
    Rectangle {
        id: footer
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: 56; color: Theme.headerBg
        Rectangle { anchors { left: parent.left; right: parent.right; top: parent.top } height: 1; color: Theme.border; opacity: 0.6 }
        Row {
            anchors { left: parent.left; leftMargin: 18; verticalCenter: parent.verticalCenter }
            spacing: 10
            visible: !(ed.track && ed.track.remote)   // no file next to a streamed song
            Rectangle {
                id: sidecar
                property bool checked: false
                width: 20; height: 20; radius: 5; anchors.verticalCenter: parent.verticalCenter
                color: checked ? Theme.accent : "transparent"; border.color: checked ? Theme.accent : Theme.dimFg; border.width: 2
                Icon { anchors.centerIn: parent; visible: sidecar.checked; name: "check"; size: 14; color: "white" }
                MouseArea { anchors.fill: parent; onClicked: sidecar.checked = !sidecar.checked }
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "Salvar também como arquivo .lrc ao lado da música"
                color: Theme.fg; font.family: Theme.font; font.pointSize: Theme.fontSize
                MouseArea { anchors.fill: parent; onClicked: sidecar.checked = !sidecar.checked }
            }
        }
        Row {
            anchors { right: parent.right; rightMargin: 18; verticalCenter: parent.verticalCenter }
            spacing: 10
            Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: !ed.saved || !ed.allStamped
                text: ed.allStamped ? "Salve para poder enviar" : "Sincronize todas as linhas para enviar ao LRCLIB"
                color: Theme.dimFg; font.family: Theme.font; font.pointSize: Theme.fontSize - 1
            }
            FlatButton {
                text: ed.publishing ? "Enviando…" : "Enviar ao LRCLIB"
                color: Theme.hover
                opacity: ed.saved && ed.allStamped && !ed.publishing ? 1 : 0.45
                onClicked: if (ed.saved && ed.allStamped && !ed.publishing) { ed.publishing = true; ed.publish() }
            }
        }
    }
}
