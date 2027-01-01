import QtQuick
import Cerynth.Native

// The person's menu: who is signed in, how the machine is doing, quiet
// settings, and how to leave.
Item {
    id: menu
    required property Item desk
    anchors.fill: parent
    z: 1700
    visible: desk.menuOpen
    property string confirm: ""
    onVisibleChanged: confirm = ""
    TapHandler {
        onTapped: menu.desk.menuOpen = false
    }
    component Action: Rectangle {
        id: action
        property string glyph
        property string label
        property string hint
        property bool danger: false
        signal triggered
        width: parent ? parent.width : 280
        height: 38
        radius: Theme.radiusControl
        color: hover.hovered ? (danger ? Qt.rgba(0.93, 0.49, 0.53, 0.16) : Qt.rgba(1, 1, 1, 0.06)) : "transparent"
        Icon {
            x: 10
            anchors.verticalCenter: parent.verticalCenter
            name: action.glyph
            size: 18
            color: action.danger ? Theme.rose : Theme.moon
        }
        Text {
            x: 40
            anchors.verticalCenter: parent.verticalCenter
            text: action.label
            color: action.danger ? Theme.rose : Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
        Text {
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            text: action.hint
            color: Theme.fog
            font.family: Theme.sans
            font.pixelSize: Theme.small
        }
        HoverHandler {
            id: hover
        }
        TapHandler {
            onTapped: action.triggered()
        }
        Accessible.role: Accessible.Button
        Accessible.name: label
    }
    Glass {
        strong: true
        x: menu.width - width - 8
        y: 44
        width: 320
        height: column.implicitHeight + 32
        TapHandler {}
        Column {
            id: column
            x: 16
            y: 16
            width: parent.width - 32
            spacing: 4
            Row {
                spacing: 12
                bottomPadding: 10
                Rectangle {
                    width: 44
                    height: 44
                    radius: 22
                    color: Theme.heather
                    Text {
                        anchors.centerIn: parent
                        text: (Native.system.fullName || "?").charAt(0).toUpperCase()
                        color: Theme.night
                        font.family: Theme.serif
                        font.pixelSize: 26
                    }
                }
                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        text: Native.system.fullName
                        color: Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: Theme.lead
                        font.weight: Font.Medium
                    }
                    Text {
                        text: Native.system.user + " on " + Native.system.host
                        color: Theme.mist
                        font.family: Theme.sans
                        font.pixelSize: Theme.small
                    }
                }
            }
            Meter {
                width: parent.width
                label: "Processor"
                detail: Math.round(Native.system.cpu * 100) + "%"
                value: Native.system.cpu
            }
            Item {
                width: 1
                height: 6
            }
            Meter {
                width: parent.width
                label: "Memory"
                detail: Theme.bytes(Native.system.memory * Native.system.memoryTotal) + " of " + Theme.bytes(Native.system.memoryTotal)
                value: Native.system.memory
                tone: Theme.heather
            }
            Item {
                width: 1
                height: 8
            }
            Toggle {
                label: "Calm motion"
                checked: Theme.calm
                onToggled: Theme.calm = !Theme.calm
            }
            Toggle {
                label: "Do not disturb"
                checked: menu.desk.dnd
                onToggled: menu.desk.dnd = !menu.desk.dnd
            }
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.hairline
            }
            Action {
                glyph: "settings"
                label: "Settings"
                onTriggered: {
                    menu.desk.menuOpen = false;
                    menu.desk.openApp("settings");
                }
            }
            Action {
                glyph: "lock"
                label: "Lock"
                hint: "Meta+L"
                onTriggered: menu.desk.lock()
            }
            Action {
                glyph: "moon"
                label: "Suspend"
                onTriggered: {
                    menu.desk.lock();
                    Native.power.suspend();
                }
            }
            Action {
                glyph: "logout"
                label: menu.confirm === "logout" ? "Log out now" : "Log out"
                danger: menu.confirm === "logout"
                onTriggered: menu.confirm === "logout" ? Native.power.logOut() : menu.confirm = "logout"
            }
            Action {
                glyph: "restart"
                label: menu.confirm === "reboot" ? "Restart now" : "Restart"
                danger: menu.confirm === "reboot"
                onTriggered: menu.confirm === "reboot" ? Native.power.reboot() : menu.confirm = "reboot"
            }
            Action {
                glyph: "power"
                label: menu.confirm === "off" ? "Power off now" : "Power off"
                danger: true
                onTriggered: menu.confirm === "off" ? Native.power.powerOff() : menu.confirm = "off"
            }
            Text {
                visible: menu.confirm !== "" && menu.desk.spots.length > 0
                width: parent.width
                wrapMode: Text.Wrap
                topPadding: 4
                text: menu.desk.spots.length + (menu.desk.spots.length === 1 ? " agent is" : " agents are") + " still working and will be stopped."
                color: Theme.antler
                font.family: Theme.sans
                font.pixelSize: Theme.small
            }
        }
    }
}
