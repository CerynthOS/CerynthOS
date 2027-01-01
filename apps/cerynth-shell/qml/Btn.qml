import QtQuick
import QtQuick.Controls.Basic

// Buttons: "primary" (jade), "quiet" (outline), "danger" (rose), "attention" (gold).
Button {
    id: control
    property string kind: "quiet"
    property string glyph: ""
    readonly property color tone: kind === "primary" ? Theme.jade : kind === "danger" ? Theme.rose : kind === "attention" ? Theme.antler : Theme.moon
    implicitHeight: 34
    leftPadding: glyph ? 10 : 14
    rightPadding: 14
    font.family: Theme.sans
    font.pixelSize: Theme.body
    font.weight: Font.Medium
    focusPolicy: Qt.StrongFocus
    contentItem: Row {
        spacing: 7
        Icon {
            visible: control.glyph !== ""
            name: control.glyph
            size: 16
            color: control.kind === "quiet" ? Theme.moon : Theme.night
            anchors.verticalCenter: parent.verticalCenter
        }
        Text {
            text: control.text
            font: control.font
            color: control.kind === "quiet" ? Theme.moon : Theme.night
            anchors.verticalCenter: parent.verticalCenter
        }
    }
    background: Rectangle {
        radius: Theme.radiusControl
        color: control.kind === "quiet" ? (control.hovered ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(1, 1, 1, 0.03)) : Qt.lighter(control.tone, control.down ? 0.9 : control.hovered ? 1.08 : 1.0)
        border.color: control.visualFocus ? Theme.antler : control.kind === "quiet" ? Theme.hairlineStrong : "transparent"
        border.width: control.visualFocus ? 2 : 1
        opacity: control.enabled ? 1 : 0.4
        Behavior on color {
            ColorAnimation {
                duration: Theme.quick
            }
        }
    }
}
