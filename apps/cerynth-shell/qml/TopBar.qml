import QtQuick
import Cerynth.Native

// Thin glass bar: the mark (opens the launcher), workspaces and the focused
// window on the left; the time in the middle; agents, Guard, network, power
// and the person on the right.
Item {
    id: bar
    required property Item desk
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    height: 36
    z: 1000
    visible: !desk.locked
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0.07, 0.12, 0.14, 0.78)
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: Theme.hairline
        }
    }
    component BarButton: Rectangle {
        id: button
        property alias hovered: hover.hovered
        signal clicked
        implicitHeight: 28
        radius: 7
        color: hover.hovered ? Qt.rgba(1, 1, 1, 0.08) : "transparent"
        HoverHandler {
            id: hover
        }
        TapHandler {
            onTapped: button.clicked()
        }
    }
    component Label: Text {
        color: Theme.moon
        font.family: Theme.sans
        font.pixelSize: 13
        font.weight: Font.Medium
        font.features: {
            "tnum": 1
        }
    }

    Row {
        anchors.left: parent.left
        anchors.leftMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6
        BarButton {
            width: 34
            onClicked: bar.desk.launcherOpen = !bar.desk.launcherOpen
            Accessible.name: "Open apps and agents"
            Icon {
                anchors.centerIn: parent
                name: "mark"
                size: 20
                color: bar.desk.launcherOpen ? Theme.antler : Theme.jade
            }
        }
        Row {
            anchors.verticalCenter: parent.verticalCenter
            spacing: 5
            Repeater {
                model: bar.desk.workspaces
                delegate: Rectangle {
                    id: pill
                    required property int index
                    readonly property bool current: bar.desk.workspace === index
                    readonly property bool used: bar.desk.frames.some(f => f.workspace === index)
                    anchors.verticalCenter: parent.verticalCenter
                    width: current ? 22 : 8
                    height: 8
                    radius: 4
                    color: current ? Theme.jade : used ? Theme.mist : Qt.rgba(1, 1, 1, 0.16)
                    Behavior on width {
                        NumberAnimation {
                            duration: Theme.quick
                        }
                    }
                    TapHandler {
                        margin: 6
                        onTapped: bar.desk.workspace = pill.index
                    }
                    Accessible.name: "Workspace " + (index + 1)
                }
            }
        }
        Item {
            width: 10
            height: 1
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: bar.desk.activeFrame ? bar.desk.activeFrame.title : ""
            color: Theme.mist
            font.weight: Font.Normal
            elide: Text.ElideRight
            width: Math.min(implicitWidth, bar.width / 2 - 260)
        }
    }

    BarButton {
        anchors.centerIn: parent
        width: clock.implicitWidth + 20
        onClicked: bar.desk.openApp("activity")
        Label {
            id: clock
            anchors.centerIn: parent
            property date now: new Date()
            text: now.toLocaleDateString(Qt.locale(), "ddd d MMM") + "   " + now.toLocaleTimeString(Qt.locale(), "HH:mm")
            Timer {
                interval: 1000
                running: true
                repeat: true
                onTriggered: clock.now = new Date()
            }
        }
    }

    Row {
        anchors.right: parent.right
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        spacing: 4
        // Agents at work, with the machine's recent CPU as a small trace.
        BarButton {
            width: agentsRow.implicitWidth + 16
            onClicked: bar.desk.openApp("agents")
            Accessible.name: "Agents"
            Row {
                id: agentsRow
                anchors.centerIn: parent
                spacing: 8
                Canvas {
                    id: trace
                    width: 34
                    height: 14
                    anchors.verticalCenter: parent.verticalCenter
                    property var points: Native.system.cpuHistory
                    onPointsChanged: requestPaint()
                    onPaint: {
                        const ctx = getContext("2d");
                        ctx.reset();
                        const pts = points || [];
                        if (pts.length < 2)
                            return;
                        ctx.strokeStyle = Theme.jade;
                        ctx.lineWidth = 1.4;
                        ctx.beginPath();
                        for (let i = 0; i < pts.length; ++i) {
                            const x = i / (pts.length - 1) * width;
                            const y = height - 1 - Math.min(1, pts[i]) * (height - 2);
                            i ? ctx.lineTo(x, y) : ctx.moveTo(x, y);
                        }
                        ctx.stroke();
                    }
                }
                Label {
                    readonly property int active: bar.desk.spots.length
                    text: active === 1 ? "1 agent" : active + " agents"
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
        // Guard: gold when something waits for the person.
        BarButton {
            width: guardRow.implicitWidth + 16
            onClicked: bar.desk.sheetOpen = !bar.desk.sheetOpen
            Accessible.name: bar.desk.pending.length ? bar.desk.pending.length + " approvals waiting" : "Guard"
            Row {
                id: guardRow
                anchors.centerIn: parent
                spacing: 6
                Icon {
                    name: "guard"
                    size: 17
                    color: bar.desk.pending.length ? Theme.antler : bar.desk.guard ? Theme.moon : Theme.fog
                    anchors.verticalCenter: parent.verticalCenter
                }
                Rectangle {
                    visible: bar.desk.pending.length > 0
                    width: Math.max(18, count.implicitWidth + 10)
                    height: 18
                    radius: 9
                    color: Theme.antler
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        id: count
                        anchors.centerIn: parent
                        text: bar.desk.pending.length
                        color: Theme.night
                        font.family: Theme.sans
                        font.pixelSize: 11
                        font.weight: Font.Bold
                    }
                }
            }
        }
        BarButton {
            width: 30
            Accessible.name: Native.system.network
            Icon {
                anchors.centerIn: parent
                name: Native.system.network === "Wi-Fi" ? "wifi" : Native.system.network === "Wired" ? "wired" : "offline"
                size: 17
                color: Native.system.network === "Offline" ? Theme.fog : Theme.moon
            }
        }
        BarButton {
            visible: Native.system.battery >= 0
            width: batteryRow.implicitWidth + 14
            Row {
                id: batteryRow
                anchors.centerIn: parent
                spacing: 5
                Item {
                    width: 20
                    height: 17
                    anchors.verticalCenter: parent.verticalCenter
                    Icon {
                        anchors.fill: parent
                        name: "battery"
                        size: 20
                        color: Native.system.battery < 15 && !Native.system.charging ? Theme.rose : Theme.moon
                    }
                    Rectangle {
                        x: 5
                        y: 7
                        height: 3.6
                        radius: 1
                        width: 9 * Math.max(0, Native.system.battery) / 100
                        color: Native.system.charging ? Theme.jade : Theme.moon
                    }
                }
                Label {
                    text: Native.system.battery + "%"
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
        BarButton {
            width: 34
            onClicked: bar.desk.menuOpen = !bar.desk.menuOpen
            Accessible.name: "System menu"
            Rectangle {
                anchors.centerIn: parent
                width: 24
                height: 24
                radius: 12
                color: Theme.heather
                Text {
                    anchors.centerIn: parent
                    text: (Native.system.fullName || "?").charAt(0).toUpperCase()
                    color: Theme.night
                    font.family: Theme.sans
                    font.pixelSize: 12
                    font.weight: Font.Bold
                }
            }
        }
    }
}
