import QtQuick

// Translucent panel over the terrain with a hairline edge and a faint top light.
Rectangle {
    property bool strong: false
    color: strong ? Theme.glassStrong : Theme.glass
    radius: Theme.radiusPanel
    border.color: Theme.hairline
    border.width: 1
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 1
        height: Math.min(parent.height / 2, 60)
        radius: parent.radius
        gradient: Gradient {
            GradientStop {
                position: 0
                color: Qt.rgba(1, 1, 1, 0.045)
            }
            GradientStop {
                position: 1
                color: "transparent"
            }
        }
    }
}
