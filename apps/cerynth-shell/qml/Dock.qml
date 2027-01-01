import QtQuick
import Cerynth.Native

// Floating dock: the agent apps, then everyday apps, then windows of other
// running apps. A short line marks open windows; gold marks requests.
Item {
    id: dock
    required property Item desk
    readonly property int reserved: 84
    readonly property var pinned: {
        const pick = ids => Native.apps.first(ids);
        return [pick(["org.kde.konsole", "foot", "com.system76.CosmicTerm", "Alacritty", "kitty", "org.gnome.Console"]), pick(["org.kde.dolphin", "org.gnome.Nautilus", "com.system76.CosmicFiles", "thunar"]), pick(["firefox", "org.mozilla.firefox", "chromium", "google-chrome", "brave-browser", "org.kde.falkon"]), pick(["org.kde.kate", "org.gnome.TextEditor", "com.system76.CosmicEdit", "code", "org.kde.kwrite"])].filter(a => a && a.appId);
    }
    readonly property var others: desk.frames.filter(f => f.kind === "surface" && !pinned.some(p => "wl:" + p.appId === f.appKey))
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    anchors.bottomMargin: 12
    width: row.implicitWidth + 20
    height: 62
    z: 900
    visible: !desk.locked

    Glass {
        anchors.fill: parent
        radius: 20
        strong: true
    }
    component Tile: Item {
        id: tile
        property string glyph: ""
        property string iconSource: ""
        property string label
        property bool running: false
        property bool current: false
        property int badge: 0
        signal clicked
        width: 46
        height: 46
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        Rectangle {
            anchors.fill: parent
            radius: 13
            color: tip.visible ? Qt.rgba(1, 1, 1, 0.09) : tile.current ? Qt.rgba(0.44, 0.72, 0.63, 0.14) : "transparent"
            scale: press.pressed ? 0.92 : 1
            Behavior on scale {
                NumberAnimation {
                    duration: Theme.quick
                }
            }
            Icon {
                visible: tile.glyph !== ""
                anchors.centerIn: parent
                name: tile.glyph
                size: 24
                color: tile.current ? Theme.jade : Theme.moon
            }
            Image {
                visible: tile.glyph === ""
                anchors.centerIn: parent
                source: tile.iconSource
                sourceSize: Qt.size(64, 64)
                width: 30
                height: 30
                smooth: true
            }
        }
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.bottom
            anchors.topMargin: 1
            visible: tile.running
            width: tile.current ? 14 : 4
            height: 3
            radius: 1.5
            color: Theme.jade
            Behavior on width {
                NumberAnimation {
                    duration: Theme.quick
                }
            }
        }
        Rectangle {
            visible: tile.badge > 0
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 2
            width: 17
            height: 17
            radius: 8.5
            color: Theme.antler
            border.color: Theme.night
            border.width: 2
            Text {
                anchors.centerIn: parent
                text: tile.badge
                color: Theme.night
                font.family: Theme.sans
                font.pixelSize: 10
                font.weight: Font.Bold
            }
        }
        HoverHandler {
            id: hover
        }
        TapHandler {
            id: press
            onTapped: tile.clicked()
        }
        Rectangle {
            id: tip
            visible: hover.hovered
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.top
            anchors.bottomMargin: 14
            width: tipText.implicitWidth + 18
            height: 28
            radius: 8
            color: Theme.glassStrong
            border.color: Theme.hairline
            Text {
                id: tipText
                anchors.centerIn: parent
                text: tile.label
                color: Theme.moon
                font.family: Theme.sans
                font.pixelSize: 12
            }
        }
        Accessible.role: Accessible.Button
        Accessible.name: label
    }
    component Divider: Rectangle {
        width: 1
        height: 28
        color: Theme.hairlineStrong
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
    }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 6
        Repeater {
            model: ["agents", "approvals", "terminal", "models", "activity"]
            delegate: Tile {
                id: builtin
                required property string modelData
                readonly property var spec: dock.desk.builtins[modelData]
                readonly property Item frame: dock.desk.frames.find(f => f.appKey === modelData) || null
                glyph: spec.glyph
                label: spec.title
                running: frame !== null
                current: frame !== null && dock.desk.activeFrame === frame
                badge: modelData === "approvals" ? dock.desk.pending.length : 0
                onClicked: frame ? dock.desk.toggleFrame(frame) : dock.desk.openApp(modelData)
            }
        }
        Divider {
            visible: dock.pinned.length > 0
        }
        Repeater {
            model: dock.pinned
            delegate: Tile {
                id: app
                required property var modelData
                readonly property var windows: dock.desk.frames.filter(f => f.appKey === "wl:" + modelData.appId)
                iconSource: "image://icon/" + modelData.icon
                label: modelData.name
                running: windows.length > 0
                current: windows.indexOf(dock.desk.activeFrame) >= 0
                onClicked: windows.length ? dock.desk.toggleFrame(windows[0]) : dock.desk.launchDesktopApp(modelData)
            }
        }
        Repeater {
            model: dock.others
            delegate: Tile {
                required property Item modelData
                iconSource: modelData.iconSource
                label: modelData.title
                running: true
                current: dock.desk.activeFrame === modelData
                onClicked: dock.desk.toggleFrame(modelData)
            }
        }
        Divider {}
        Tile {
            glyph: "settings"
            label: "Settings"
            readonly property Item frame: dock.desk.frames.find(f => f.appKey === "settings") || null
            running: frame !== null
            current: frame !== null && dock.desk.activeFrame === frame
            onClicked: frame ? dock.desk.toggleFrame(frame) : dock.desk.openApp("settings")
        }
        Tile {
            glyph: "grid"
            label: "All apps"
            current: dock.desk.launcherOpen
            onClicked: dock.desk.launcherOpen = !dock.desk.launcherOpen
        }
    }
}
