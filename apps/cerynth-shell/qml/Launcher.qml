import QtQuick
import QtQuick.Effects
import Cerynth.Native

// Meta opens this: one line to open any app or hand a task to an agent.
Item {
    id: launcher
    required property Item desk
    anchors.fill: parent
    z: 2000
    visible: opacity > 0
    opacity: desk.launcherOpen ? 1 : 0
    Behavior on opacity {
        NumberAnimation {
            duration: Theme.quick
        }
    }
    property int selected: 0
    readonly property string query: input.text.trim()
    readonly property var results: Native.apps ? Native.apps.search(query, query ? 18 : 30) : []
    readonly property bool offersAgent: query.length > 0
    onVisibleChanged: if (visible) {
        input.text = "";
        selected = 0;
        input.forceActiveFocus();
    } else if (desk.activeFrame) {
        desk.activeFrame.focusContent();
    }
    function activate(index) {
        if (index < 0 && offersAgent) {
            desk.launcherOpen = false;
            desk.startAgentTask(query);
            return;
        }
        const app = results[index];
        if (!app)
            return;
        desk.launcherOpen = false;
        desk.launchDesktopApp(app);
    }
    // Veil: the terrain stays faintly visible through it.
    MultiEffect {
        anchors.fill: parent
        source: launcher.desk.scene
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 1.0
        blurMax: 48
        visible: launcher.visible && GraphicsInfo.api !== GraphicsInfo.Software
    }
    Rectangle {
        anchors.fill: parent
        // Lighter over the blur, darker where software rendering cannot blur.
        color: Qt.rgba(0.06, 0.1, 0.12, GraphicsInfo.api === GraphicsInfo.Software ? 0.82 : 0.5)
    }
    TapHandler {
        onTapped: launcher.desk.launcherOpen = false
    }
    Column {
        id: column
        width: Math.min(860, parent.width - 96)
        anchors.horizontalCenter: parent.horizontalCenter
        y: parent.height * 0.14
        spacing: 26
        TextInput {
            id: input
            width: parent.width
            color: Theme.moon
            font.family: Theme.serif
            font.pixelSize: Theme.display
            selectionColor: Theme.jadeDeep
            clip: true
            Accessible.name: "Search apps or describe a task for an agent"
            Text {
                visible: !input.text
                text: "Open an app, or tell an agent what to do"
                color: Theme.fog
                font: input.font
            }
            Keys.onEscapePressed: launcher.desk.launcherOpen = false
            Keys.onReturnPressed: event => launcher.activate((event.modifiers & Qt.ShiftModifier) || launcher.results.length === 0 || launcher.selected < 0 ? -1 : launcher.selected)
            Keys.onDownPressed: launcher.selected = Math.min(launcher.results.length - 1, launcher.selected + (launcher.selected < 0 ? 1 : 6))
            Keys.onUpPressed: launcher.selected = launcher.selected - 6 < 0 ? (launcher.offersAgent ? -1 : 0) : launcher.selected - 6
            Keys.onTabPressed: launcher.selected = Math.min(launcher.results.length - 1, launcher.selected + 1)
            Keys.onBacktabPressed: launcher.selected = Math.max(launcher.offersAgent ? -1 : 0, launcher.selected - 1)
            onTextChanged: launcher.selected = launcher.results.length ? 0 : -1
        }
        Rectangle {
            width: parent.width
            height: 1
            color: Theme.hairlineStrong
        }
        // Hand the words to an agent.
        Rectangle {
            visible: launcher.offersAgent
            width: parent.width
            height: 56
            radius: Theme.radiusPanel
            color: launcher.selected < 0 ? Qt.rgba(0.89, 0.72, 0.38, 0.16) : Qt.rgba(1, 1, 1, 0.04)
            border.color: launcher.selected < 0 ? Theme.antler : Theme.hairline
            Row {
                anchors.left: parent.left
                anchors.leftMargin: 18
                anchors.verticalCenter: parent.verticalCenter
                spacing: 14
                Icon {
                    name: "sparkle"
                    size: 22
                    color: Theme.antler
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Start an agent on “" + launcher.query + "”"
                    color: Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.lead
                    elide: Text.ElideRight
                    width: column.width - 240
                }
            }
            Text {
                anchors.right: parent.right
                anchors.rightMargin: 18
                anchors.verticalCenter: parent.verticalCenter
                text: "Shift+Return"
                color: Theme.mist
                font.family: Theme.sans
                font.pixelSize: Theme.small
            }
            TapHandler {
                onTapped: launcher.activate(-1)
            }
        }
        Grid {
            id: grid
            columns: 6
            width: parent.width
            columnSpacing: 0
            rowSpacing: 6
            Repeater {
                model: launcher.results
                delegate: Item {
                    id: app
                    required property var modelData
                    required property int index
                    width: grid.width / 6
                    height: 112
                    readonly property bool chosen: launcher.selected === index
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 4
                        radius: Theme.radiusPanel
                        color: app.chosen ? Qt.rgba(0.44, 0.72, 0.63, 0.16) : hover.hovered ? Qt.rgba(1, 1, 1, 0.06) : "transparent"
                        border.color: app.chosen ? Theme.jade : "transparent"
                    }
                    Image {
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 16
                        source: "image://icon/" + app.modelData.icon
                        sourceSize: Qt.size(96, 96)
                        width: 48
                        height: 48
                    }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 74
                        width: parent.width - 16
                        horizontalAlignment: Text.AlignHCenter
                        text: app.modelData.name
                        color: Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: 13
                        elide: Text.ElideRight
                        maximumLineCount: 1
                    }
                    HoverHandler {
                        id: hover
                        onHoveredChanged: if (hovered)
                            launcher.selected = app.index
                    }
                    TapHandler {
                        onTapped: launcher.activate(app.index)
                    }
                }
            }
        }
        Text {
            visible: launcher.results.length === 0 && !launcher.offersAgent
            text: Native.apps && Native.apps.count === 0 ? "No desktop applications are installed." : ""
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
    }
}
