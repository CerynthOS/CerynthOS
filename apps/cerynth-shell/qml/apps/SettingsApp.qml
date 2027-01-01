import QtQuick
import QtQuick.Controls.Basic
import Cerynth.Native

// Appearance, keys and the facts about this installation.
Rectangle {
    id: app
    property Item desk: null
    color: Theme.night
    radius: Theme.radiusWindow
    property string page: "appearance"
    Column {
        id: nav
        x: 20
        y: 26
        width: 190
        spacing: 4
        Text {
            text: "Settings"
            color: Theme.moon
            font.family: Theme.serif
            font.pixelSize: 36
            bottomPadding: 14
            leftPadding: 10
        }
        Repeater {
            model: [
                {
                    key: "appearance",
                    label: "Appearance"
                },
                {
                    key: "keys",
                    label: "Keyboard"
                },
                {
                    key: "about",
                    label: "About"
                }
            ]
            delegate: Rectangle {
                id: item
                required property var modelData
                width: nav.width
                height: 38
                radius: Theme.radiusControl
                color: app.page === modelData.key ? Qt.rgba(0.44, 0.72, 0.63, 0.14) : hover.hovered ? Qt.rgba(1, 1, 1, 0.05) : "transparent"
                Text {
                    x: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: item.modelData.label
                    color: app.page === item.modelData.key ? Theme.moon : Theme.mist
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                    font.weight: app.page === item.modelData.key ? Font.DemiBold : Font.Normal
                }
                HoverHandler {
                    id: hover
                }
                TapHandler {
                    onTapped: app.page = item.modelData.key
                }
            }
        }
    }
    Rectangle {
        x: nav.x + nav.width + 20
        width: 1
        height: parent.height
        color: Theme.hairline
    }
    component Fact: Item {
        id: fact
        property string label
        property string value
        width: parent ? parent.width : 400
        height: 44
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: fact.label
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
        Text {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width * 0.62
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideMiddle
            text: fact.value
            color: Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: 1
            color: Theme.hairline
        }
    }
    ScrollView {
        x: nav.x + nav.width + 44
        y: 30
        width: parent.width - x - 32
        height: parent.height - 50
        contentWidth: availableWidth
        clip: true
        Column {
            width: parent.width
            spacing: 6
            // Appearance
            Column {
                visible: app.page === "appearance"
                width: parent.width
                spacing: 18
                Text {
                    text: "Appearance"
                    color: Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.title
                    font.weight: Font.DemiBold
                }
                Toggle {
                    width: parent.width
                    label: "Calm motion"
                    detail: "Stops the terrain drifting and removes window animations."
                    checked: Theme.calm
                    onToggled: Theme.calm = !Theme.calm
                }
                Text {
                    text: "Contour lines"
                    color: Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                    leftPadding: 10
                }
                Row {
                    leftPadding: 10
                    spacing: 6
                    Repeater {
                        model: [
                            {
                                label: "Sparse",
                                value: 11
                            },
                            {
                                label: "Balanced",
                                value: 18
                            },
                            {
                                label: "Dense",
                                value: 28
                            }
                        ]
                        delegate: Rectangle {
                            id: chip
                            required property var modelData
                            readonly property bool on: Theme.density === modelData.value
                            width: chipText.implicitWidth + 26
                            height: 32
                            radius: 16
                            color: on ? Theme.moon : "transparent"
                            border.color: on ? Theme.moon : Theme.hairlineStrong
                            Text {
                                id: chipText
                                anchors.centerIn: parent
                                text: chip.modelData.label
                                color: chip.on ? Theme.night : Theme.moon
                                font.family: Theme.sans
                                font.pixelSize: Theme.body
                            }
                            TapHandler {
                                onTapped: Theme.density = chip.modelData.value
                            }
                        }
                    }
                }
                Text {
                    text: "Each running agent raises a hill on the terrain, higher as it works harder. A gold ring means it is waiting for you."
                    width: parent.width
                    wrapMode: Text.Wrap
                    color: Theme.mist
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                    lineHeight: 1.3
                }
            }
            // Keyboard
            Column {
                visible: app.page === "keys"
                width: parent.width
                Text {
                    text: "Keyboard"
                    color: Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.title
                    font.weight: Font.DemiBold
                    bottomPadding: 10
                }
                Text {
                    width: parent.width
                    wrapMode: Text.Wrap
                    bottomPadding: 8
                    text: "Inside another desktop, Ctrl+Alt works wherever Meta is listed."
                    color: Theme.mist
                    font.family: Theme.sans
                    font.pixelSize: Theme.small + 1
                }
                Repeater {
                    model: [["Meta", "Open apps or start an agent"], ["Meta+A", "Approvals and permissions"], ["Meta+N", "New agent"], ["Meta+T", "Agent terminal"], ["Meta+Return", "Terminal app"], ["Meta+L", "Lock"], ["Meta+Q", "Close window"], ["Meta+Up / Down", "Maximize, minimize"], ["Meta+Left / Right", "Snap to half"], ["Meta+1 … 4", "Switch workspace"], ["Meta+Shift+Left / Right", "Move window to workspace"], ["Alt+Tab", "Switch windows"]]
                    delegate: Fact {
                        required property var modelData
                        label: modelData[1]
                        value: modelData[0]
                    }
                }
            }
            // About
            Column {
                visible: app.page === "about"
                width: parent.width
                Row {
                    spacing: 14
                    bottomPadding: 18
                    Icon {
                        name: "mark"
                        size: 52
                        color: Theme.jade
                    }
                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        Text {
                            text: "CerynthOS"
                            color: Theme.moon
                            font.family: Theme.serif
                            font.pixelSize: 36
                        }
                        Text {
                            text: "Desktop " + Native.version + (Native.demo ? ", demo data" : "")
                            color: Theme.mist
                            font.family: Theme.sans
                            font.pixelSize: Theme.small + 1
                        }
                    }
                }
                Fact {
                    label: "Computer"
                    value: Native.system.host
                }
                Fact {
                    label: "Kernel"
                    value: Native.system.kernel
                }
                Fact {
                    label: "Memory"
                    value: Theme.bytes(Native.system.memoryTotal)
                }
                Fact {
                    label: "Guard"
                    value: app.desk && app.desk.guard ? "Connected" : "Not running"
                }
                Fact {
                    label: "Agent service"
                    value: app.desk && app.desk.view && !app.desk.view.stale ? "Connected" : "Not running"
                }
                Fact {
                    label: "Windows"
                    value: Native.compositor ? "Hosting apps on " + Native.socketName : "Preview, apps open outside"
                }
                Fact {
                    label: "Installed apps"
                    value: Native.apps.count
                }
            }
        }
    }
}
