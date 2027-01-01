import QtQuick

// One request from Guard, in words first and in exact terms underneath.
// The person picks how long the answer lasts, then allows or denies.
Rectangle {
    id: card
    required property var item
    required property Item desk
    property string scope: "once"
    property bool confirming: false
    property real now: Date.now() / 1000
    readonly property bool expired: item.expires <= now
    readonly property var verbs: ({
            "git.push": "push to",
            "net.egress": "connect to",
            "fs.read": "read",
            "fs.write": "change",
            "tool.exec": "run",
            "credential.use": "use the credential",
            "session.spawn": "start a helper agent",
            "inference.use": "use the model",
            "gpu.use": "use the GPU"
        })
    width: parent ? parent.width : 380
    implicitHeight: body.implicitHeight + 32
    radius: Theme.radiusPanel
    color: Qt.rgba(0.89, 0.72, 0.38, 0.07)
    border.color: Qt.rgba(0.89, 0.72, 0.38, 0.35)
    Timer {
        interval: 1000
        running: card.visible
        repeat: true
        onTriggered: card.now = Date.now() / 1000
    }
    Column {
        id: body
        x: 16
        y: 16
        width: parent.width - 32
        spacing: 10
        Row {
            spacing: 8
            width: parent.width
            Rectangle {
                width: 8
                height: 8
                radius: 4
                color: Theme.antler
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: card.desk.sessionName(card.item.session)
                color: Theme.antler
                font.family: Theme.sans
                font.pixelSize: Theme.small + 1
                font.weight: Font.DemiBold
            }
            Text {
                text: card.expired ? "expired" : Math.max(0, Math.ceil((card.item.expires - card.now) / 60)) + " min left"
                color: Theme.mist
                font.family: Theme.sans
                font.pixelSize: Theme.small
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        Text {
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: card.item.clear ? "Wants to " + (card.verbs[card.item.kind] || card.item.kind) + " " + card.item.target : "Details are hidden. Only denying is possible here."
            color: Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.lead
            font.weight: Font.Medium
        }
        Text {
            width: parent.width
            text: (card.item.risk === "high" ? "High risk" : card.item.risk === "medium" ? "Medium risk" : "Low risk") + (card.item.task ? "   Task " + card.item.task : "")
            color: card.item.risk === "high" ? Theme.rose : card.item.risk === "medium" ? Theme.antler : Theme.jade
            font.family: Theme.sans
            font.pixelSize: Theme.small
        }
        Rectangle {
            visible: !!card.item.args
            width: parent.width
            height: args.implicitHeight + 20
            radius: Theme.radiusControl
            color: Qt.rgba(0, 0, 0, 0.28)
            Text {
                id: args
                x: 12
                y: 10
                width: parent.width - 24
                text: card.item.args || ""
                textFormat: Text.PlainText
                wrapMode: Text.WrapAnywhere
                color: Theme.moon
                font.family: Theme.mono
                font.pixelSize: 12
            }
        }
        // How long the answer lasts.
        Row {
            visible: !!card.item.scopable
            spacing: 4
            Repeater {
                model: [
                    {
                        value: "once",
                        label: "Just this once"
                    },
                    {
                        value: "task",
                        label: "For this task"
                    },
                    {
                        value: "session",
                        label: "For this session"
                    }
                ].filter(o => o.value !== "task" || !!card.item.task)
                delegate: Rectangle {
                    id: chip
                    required property var modelData
                    readonly property bool on: card.scope === modelData.value
                    width: chipText.implicitWidth + 22
                    height: 30
                    radius: 15
                    color: on ? Theme.moon : "transparent"
                    border.color: on ? Theme.moon : Theme.hairlineStrong
                    Text {
                        id: chipText
                        anchors.centerIn: parent
                        text: chip.modelData.label
                        color: chip.on ? Theme.night : Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: Theme.small
                        font.weight: Font.Medium
                    }
                    TapHandler {
                        onTapped: {
                            card.scope = chip.modelData.value;
                            card.confirming = false;
                        }
                    }
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: modelData.label
                    Accessible.checked: on
                }
            }
        }
        Text {
            visible: card.confirming
            width: parent.width
            wrapMode: Text.Wrap
            text: "Later requests like this one in this " + card.scope + " will be allowed without asking, until the permission expires or you revoke it."
            color: Theme.antler
            font.family: Theme.sans
            font.pixelSize: Theme.small
        }
        Row {
            spacing: 8
            Btn {
                objectName: "deny"
                text: "Deny"
                enabled: !card.expired && !(card.desk.guard && card.desk.guard.busy)
                onClicked: card.desk.guard.submit(card.item.key, "deny")
            }
            Btn {
                objectName: "approve"
                kind: "attention"
                glyph: "check"
                text: card.confirming ? "Confirm" : card.scope === "once" ? "Allow once" : "Allow for this " + card.scope
                enabled: card.item.clear && !card.expired && !(card.desk.guard && card.desk.guard.busy)
                onClicked: {
                    if (card.scope === "once")
                        card.desk.guard.submit(card.item.key, "approve");
                    else if (!card.confirming)
                        card.confirming = true;
                    else
                        card.desk.guard.submitScoped(card.item.key, "approve", card.scope);
                }
            }
        }
    }
}
