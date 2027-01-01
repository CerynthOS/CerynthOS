import QtQuick

// A labelled bar. `value` is 0..1; unknown values show an empty track.
Column {
    id: meter
    property string label
    property string detail
    property real value: -1
    property color tone: Theme.jade
    spacing: 6
    Row {
        width: parent.width
        Text {
            width: parent.width / 2
            text: meter.label
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.small
        }
        Text {
            width: parent.width / 2
            horizontalAlignment: Text.AlignRight
            text: meter.detail
            color: Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.small
        }
    }
    Rectangle {
        width: parent.width
        height: 6
        radius: 3
        color: Qt.rgba(1, 1, 1, 0.07)
        Rectangle {
            height: parent.height
            radius: 3
            width: meter.value >= 0 ? Math.max(6, parent.width * Math.min(1, meter.value)) : 0
            color: meter.value > 0.85 ? Theme.rose : meter.tone
            Behavior on width {
                NumberAnimation {
                    duration: Theme.smooth
                    easing.type: Easing.OutCubic
                }
            }
        }
    }
}
