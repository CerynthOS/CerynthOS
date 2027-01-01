import QtQuick
import QtQuick.Controls.Basic

TextField {
    id: field
    implicitHeight: 38
    leftPadding: 12
    rightPadding: 12
    color: Theme.moon
    placeholderTextColor: Theme.fog
    selectionColor: Theme.jadeDeep
    selectedTextColor: Theme.moon
    font.family: Theme.sans
    font.pixelSize: Theme.body
    selectByMouse: true
    background: Rectangle {
        radius: Theme.radiusControl
        color: Qt.rgba(0, 0, 0, 0.22)
        border.color: field.activeFocus ? Theme.jade : Theme.hairlineStrong
        border.width: 1
    }
}
