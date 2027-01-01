import QtQuick
import QtQuick.Controls.Basic

// Everything agents did, newest first.
Rectangle {
    id: app
    property Item desk: null
    color: Theme.night
    radius: Theme.radiusWindow
    readonly property var events: desk && desk.view && desk.view.events ? desk.view.events.slice().sort((a, b) => b.timestamp_ms - a.timestamp_ms) : []
    Text {
        id: heading
        x: 32
        y: 26
        text: "Activity"
        color: Theme.moon
        font.family: Theme.serif
        font.pixelSize: 40
    }
    ListView {
        anchors.top: heading.bottom
        anchors.topMargin: 14
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: 32
        anchors.rightMargin: 32
        clip: true
        model: app.events
        spacing: 0
        delegate: Item {
            id: row
            required property var modelData
            required property int index
            width: ListView.view.width
            height: 58
            // A contour-like thread joins the events.
            Rectangle {
                x: 71
                width: 1
                height: parent.height
                color: Theme.hairlineStrong
                visible: row.index < app.events.length - 1
                y: parent.height / 2
            }
            Text {
                width: 56
                anchors.verticalCenter: parent.verticalCenter
                text: new Date(row.modelData.timestamp_ms).toLocaleTimeString(Qt.locale(), "HH:mm")
                color: Theme.fog
                font.family: Theme.sans
                font.pixelSize: Theme.small + 1
                font.features: {
                    "tnum": 1
                }
            }
            Rectangle {
                x: 67
                anchors.verticalCenter: parent.verticalCenter
                width: 9
                height: 9
                radius: 4.5
                color: row.modelData.category === "security" ? Theme.antler : row.modelData.name.indexOf("fail") >= 0 ? Theme.rose : Theme.jade
            }
            Column {
                x: 92
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - 92
                spacing: 2
                Text {
                    width: parent.width
                    elide: Text.ElideRight
                    text: app.desk.sessionName(row.modelData.session_id) + ": " + (row.modelData.name || "").replace(/_/g, " ")
                    color: Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                }
                Text {
                    text: "from " + (row.modelData.attributes && row.modelData.attributes.source ? row.modelData.attributes.source : "unknown")
                    color: Theme.mist
                    font.family: Theme.sans
                    font.pixelSize: Theme.small
                }
            }
        }
        Text {
            anchors.centerIn: parent
            visible: app.events.length === 0
            text: "Nothing has happened yet."
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
    }
}
