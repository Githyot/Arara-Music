import QtQuick

// One line of text that never wraps, so whatever sits below it stays put.
// When the text is wider than the box it slides slowly to its end and back,
// pausing at each side (like the car-radio title on Apple Music). Fits:
// centred, still.
Item {
    id: mq
    property alias text: label.text
    property alias color: label.color
    property alias font: label.font
    property bool running: true
    readonly property bool overflowing: label.implicitWidth > width + 1
    readonly property real contentWidth: Math.min(width, label.implicitWidth)
    implicitWidth: label.implicitWidth
    implicitHeight: label.implicitHeight
    clip: overflowing

    // How far the text has slid left (0 = start shown).
    property real offset: 0
    Text {
        id: label
        x: mq.overflowing ? -mq.offset : (mq.width - implicitWidth) / 2
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        onTextChanged: { mq.offset = 0; if (slide.running) slide.restart() }
    }

    SequentialAnimation {
        id: slide
        readonly property real dist: Math.max(0, label.implicitWidth - mq.width)
        running: mq.overflowing && mq.running && mq.visible
        loops: Animation.Infinite
        onRunningChanged: if (!running) mq.offset = 0
        PauseAnimation { duration: 2200 }
        NumberAnimation { target: mq; property: "offset"; from: 0; to: slide.dist; duration: Math.max(1500, slide.dist * 28); easing.type: Easing.InOutSine }
        PauseAnimation { duration: 1800 }
        NumberAnimation { target: mq; property: "offset"; from: slide.dist; to: 0; duration: Math.max(1500, slide.dist * 28); easing.type: Easing.InOutSine }
    }
}
