import QtQuick

// On/off control with a label and an optional explanation.
Rectangle {
    id: toggle
    property string label
    property string detail: ""
    property bool checked
    signal toggled
    width: parent ? parent.width : 280
    height: detail ? 54 : 40
    radius: Theme.radiusControl
    color: hover.hovered ? Qt.rgba(1, 1, 1, 0.05) : "transparent"
    Column {
        x: 10
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - 70
        spacing: 2
        Text {
            text: toggle.label
            color: Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
        Text {
            visible: toggle.detail !== ""
            width: parent.width
            elide: Text.ElideRight
            text: toggle.detail
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.small
        }
    }
    Rectangle {
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        width: 38
        height: 22
        radius: 11
        color: toggle.checked ? Theme.jade : Qt.rgba(1, 1, 1, 0.14)
        Behavior on color {
            ColorAnimation {
                duration: Theme.quick
            }
        }
        Rectangle {
            x: toggle.checked ? parent.width - width - 3 : 3
            anchors.verticalCenter: parent.verticalCenter
            width: 16
            height: 16
            radius: 8
            color: toggle.checked ? Theme.night : Theme.moon
            Behavior on x {
                NumberAnimation {
                    duration: Theme.quick
                }
            }
        }
    }
    HoverHandler {
        id: hover
    }
    TapHandler {
        onTapped: toggle.toggled()
    }
    Keys.onSpacePressed: toggled()
    activeFocusOnTab: true
    border.color: activeFocus ? Theme.antler : "transparent"
    Accessible.role: Accessible.CheckBox
    Accessible.name: label
    Accessible.checked: checked
}
