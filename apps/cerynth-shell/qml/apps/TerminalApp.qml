import QtQuick
import QtQuick.Controls.Basic

// The terminal of one agent: what it prints, and a line to answer it.
Rectangle {
    id: app
    property Item desk: null
    property string session: ""
    color: "#0F1B1F"
    radius: Theme.radiusWindow
    readonly property var controller: desk ? desk.controller : null
    readonly property var live: desk ? desk.sessions.filter(s => !["completed", "failed", "cancelled"].includes(s.state)) : []
    readonly property var current: desk ? desk.sessions.find(s => s.id === session) || null : null
    readonly property string attachTo: visible && controller && current ? current.id : ""
    onAttachToChanged: {
        if (!controller)
            return;
        if (attachTo)
            controller.attach(attachTo);
        else
            controller.detach();
    }
    onLiveChanged: if (!session && live.length)
        session = live[0].id
    Component.onDestruction: if (controller)
        controller.detach()

    Flow {
        id: tabs
        x: 14
        y: 12
        width: parent.width - 28
        spacing: 6
        Repeater {
            model: app.live
            delegate: Rectangle {
                id: tab
                required property var modelData
                readonly property bool on: app.session === modelData.id
                width: tabRow.implicitWidth + 24
                height: 30
                radius: 8
                color: on ? Theme.moss : hover.hovered ? Qt.rgba(1, 1, 1, 0.05) : "transparent"
                border.color: on ? Theme.hairlineStrong : "transparent"
                Row {
                    id: tabRow
                    anchors.centerIn: parent
                    spacing: 8
                    Rectangle {
                        width: 7
                        height: 7
                        radius: 3.5
                        color: Theme.stateColor(tab.modelData.state)
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: tab.modelData.spec.name
                        color: tab.on ? Theme.moon : Theme.mist
                        font.family: Theme.sans
                        font.pixelSize: 13
                    }
                }
                HoverHandler {
                    id: hover
                }
                TapHandler {
                    onTapped: app.session = tab.modelData.id
                }
            }
        }
        Text {
            visible: app.live.length === 0
            height: 30
            verticalAlignment: Text.AlignVCenter
            text: "No agent is running. Start one from Agents."
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: 13
        }
    }
    ScrollView {
        id: scroll
        anchors.top: tabs.bottom
        anchors.topMargin: 8
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: inputBar.top
        anchors.margins: 6
        clip: true
        TextArea {
            id: output
            readOnly: true
            textFormat: TextEdit.PlainText
            wrapMode: TextEdit.WrapAnywhere
            text: app.controller && app.current ? app.controller.terminal : ""
            onTextChanged: cursorPosition = length
            color: "#D7E4E2"
            selectionColor: Theme.jadeDeep
            selectByMouse: true
            font.family: Theme.mono
            font.pixelSize: 13
            padding: 14
            background: null
            Accessible.name: "Agent output"
        }
    }
    Rectangle {
        id: inputBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 52
        color: Qt.rgba(1, 1, 1, 0.03)
        radius: Theme.radiusWindow
        enabled: !!app.current
        Rectangle {
            width: parent.width
            height: 1
            color: Theme.hairline
        }
        Text {
            x: 18
            anchors.verticalCenter: parent.verticalCenter
            text: "›"
            color: Theme.jade
            font.family: Theme.mono
            font.pixelSize: 18
        }
        TextInput {
            id: line
            x: 38
            width: parent.width - 170
            anchors.verticalCenter: parent.verticalCenter
            color: Theme.moon
            font.family: Theme.mono
            font.pixelSize: 14
            selectionColor: Theme.jadeDeep
            focus: true
            Accessible.name: "Input for the agent"
            Text {
                visible: !line.text
                text: app.current ? "Type to " + app.current.spec.name + " and press Return" : ""
                color: Theme.fog
                font: line.font
            }
            onAccepted: {
                app.controller.send(text);
                text = "";
            }
        }
        Btn {
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            text: "Interrupt"
            onClicked: app.controller.interrupt()
        }
    }
    function forceActiveFocus() {
        line.forceActiveFocus();
    }
}
