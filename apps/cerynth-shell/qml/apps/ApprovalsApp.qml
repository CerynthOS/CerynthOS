import QtQuick

// Approvals as a window: the same view as the Guard sheet, with room.
Rectangle {
    id: app
    property Item desk: null
    color: Theme.night
    radius: Theme.radiusWindow
    Text {
        id: heading
        x: 32
        y: 26
        text: "Approvals"
        color: Theme.moon
        font.family: Theme.serif
        font.pixelSize: 40
    }
    Text {
        anchors.left: heading.left
        anchors.top: heading.bottom
        width: parent.width - 64
        wrapMode: Text.Wrap
        text: "Agents ask here before they act outside their sandbox. Guard enforces what you decide, and records it."
        color: Theme.mist
        font.family: Theme.sans
        font.pixelSize: Theme.body
    }
    Loader {
        active: app.desk !== null
        x: 32
        y: 120
        width: parent.width - 64
        height: parent.height - 140
        sourceComponent: GuardView {
            desk: app.desk
        }
    }
}
