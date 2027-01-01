import QtQuick

// Agents standing on the terrain: a point of light, its name, and a gold
// ring that breathes while the agent waits for the person.
Item {
    id: markers
    property var spots: []
    signal chosen(string id)
    Repeater {
        model: markers.spots
        delegate: Item {
            id: marker
            required property var modelData
            x: modelData.x * markers.width - 8
            y: modelData.y * markers.height - 8
            width: 16
            height: 16
            Behavior on x {
                NumberAnimation {
                    duration: 900
                    easing.type: Easing.InOutCubic
                }
            }
            Rectangle {
                id: ring
                anchors.centerIn: parent
                width: 38
                height: 38
                radius: 19
                color: "transparent"
                border.color: Theme.antler
                border.width: 1.5
                visible: marker.modelData.pending
                SequentialAnimation on scale {
                    running: ring.visible && !Theme.calm
                    loops: Animation.Infinite
                    NumberAnimation {
                        from: 0.6
                        to: 1.15
                        duration: 1400
                        easing.type: Easing.OutCubic
                    }
                    PauseAnimation {
                        duration: 300
                    }
                }
                SequentialAnimation on opacity {
                    running: ring.visible && !Theme.calm
                    loops: Animation.Infinite
                    NumberAnimation {
                        from: 0.9
                        to: 0
                        duration: 1400
                    }
                    PauseAnimation {
                        duration: 300
                    }
                }
            }
            Rectangle {
                anchors.centerIn: parent
                width: 18
                height: 18
                radius: 9
                color: marker.modelData.pending ? Theme.antler : Theme.stateColor(marker.modelData.state)
                opacity: 0.22
            }
            Rectangle {
                anchors.centerIn: parent
                width: 8
                height: 8
                radius: 4
                color: marker.modelData.pending ? Theme.antler : Theme.stateColor(marker.modelData.state)
            }
            Text {
                x: 26
                y: -3
                text: marker.modelData.name
                color: Theme.moon
                opacity: 0.86
                font.family: Theme.sans
                font.pixelSize: Theme.small + 1
                font.weight: Font.Medium
                style: Text.Raised
                styleColor: Qt.rgba(0, 0, 0, 0.35)
            }
            Text {
                x: 26
                y: 14
                text: marker.modelData.pending ? "Waiting for you" : Theme.stateLabel(marker.modelData.state)
                color: marker.modelData.pending ? Theme.antler : Theme.mist
                font.family: Theme.sans
                font.pixelSize: Theme.small - 1
            }
            MouseArea {
                anchors.fill: parent
                anchors.margins: -10
                cursorShape: Qt.PointingHandCursor
                onClicked: markers.chosen(marker.modelData.id)
            }
        }
    }
}
