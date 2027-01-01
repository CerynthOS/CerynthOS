import QtQuick
import QtQuick.Controls.Basic

// Start an agent: who does the work, where, on what, and within which limits.
// agentd sandboxes it and registers it with Guard.
ScrollView {
    id: form
    property Item desk: null
    property string harness: "generic_pty"
    property string prompt: ""
    property string priority: "normal"
    property bool submitted: false
    signal started(string id)
    signal cancelled
    contentWidth: availableWidth
    clip: true
    readonly property bool shell: harness === "generic_pty"
    readonly property var controller: desk ? desk.controller : null
    onVisibleChanged: if (visible) {
        submitted = false;
        if (!workspace.text && controller)
            workspace.text = controller.defaultWorkspace;
        name.forceActiveFocus();
    }
    component Label: Text {
        color: Theme.mist
        font.family: Theme.sans
        font.pixelSize: Theme.small
        font.weight: Font.Medium
        topPadding: 6
    }
    component Chips: Flow {
        id: chips
        property var options: []
        property string value
        signal picked(string value)
        width: parent ? parent.width : 400
        spacing: 6
        Repeater {
            model: chips.options
            delegate: Rectangle {
                id: chip
                required property var modelData
                readonly property bool on: chips.value === modelData.value
                width: chipText.implicitWidth + 26
                height: 34
                radius: 17
                color: on ? Theme.moon : hover.hovered ? Qt.rgba(1, 1, 1, 0.06) : "transparent"
                border.color: on ? Theme.moon : Theme.hairlineStrong
                Text {
                    id: chipText
                    anchors.centerIn: parent
                    text: chip.modelData.label
                    color: chip.on ? Theme.night : Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                    font.weight: Font.Medium
                }
                HoverHandler {
                    id: hover
                }
                TapHandler {
                    onTapped: chips.picked(chip.modelData.value)
                }
                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData.label
                Accessible.checked: on
            }
        }
    }
    Column {
        x: 32
        width: form.availableWidth - 64
        topPadding: 28
        bottomPadding: 28
        spacing: 8
        Text {
            text: "New agent"
            color: Theme.moon
            font.family: Theme.serif
            font.pixelSize: 40
        }
        Text {
            width: parent.width
            wrapMode: Text.Wrap
            bottomPadding: 10
            text: "It runs in its own sandbox. Anything outside it, like pushing code or reaching the network, comes to you for approval."
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.body
            lineHeight: 1.3
        }
        Label {
            text: "Name"
        }
        Field {
            id: name
            objectName: "agentName"
            width: parent.width
            placeholderText: "Repository review"
            maximumLength: 256
        }
        Label {
            text: "Who does the work"
        }
        Chips {
            options: [
                {
                    value: "generic_pty",
                    label: "Shell command"
                },
                {
                    value: "opencode",
                    label: "OpenCode"
                },
                {
                    value: "hermes",
                    label: "Hermes"
                },
                {
                    value: "codex",
                    label: "Codex"
                },
                {
                    value: "claude_code",
                    label: "Claude Code"
                }
            ]
            value: form.harness
            onPicked: v => form.harness = v
        }
        Label {
            text: "Folder it works in"
        }
        Field {
            id: workspace
            width: parent.width
            placeholderText: "/home/you/code/project"
        }
        Label {
            visible: form.shell
            text: "Command"
        }
        Field {
            id: command
            visible: form.shell
            width: parent.width
            text: "bash -i"
            font.family: Theme.mono
        }
        Label {
            visible: !form.shell
            text: "Model"
        }
        Field {
            id: model
            visible: !form.shell
            width: parent.width
            placeholderText: "qwen3:8b"
        }
        Label {
            visible: !form.shell
            text: "Task"
        }
        TextArea {
            id: task
            visible: !form.shell
            width: parent.width
            height: 110
            text: form.prompt
            onTextChanged: form.prompt = text
            placeholderText: "Make the failing tests in crates/cerynth-security pass"
            placeholderTextColor: Theme.fog
            wrapMode: TextEdit.Wrap
            color: Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.body
            padding: 12
            background: Rectangle {
                radius: Theme.radiusControl
                color: Qt.rgba(0, 0, 0, 0.22)
                border.color: task.activeFocus ? Theme.jade : Theme.hairlineStrong
            }
        }
        Label {
            text: "Priority"
        }
        Chips {
            options: [
                {
                    value: "background",
                    label: "Background"
                },
                {
                    value: "normal",
                    label: "Normal"
                },
                {
                    value: "high",
                    label: "High"
                }
            ]
            value: form.priority
            onPicked: v => form.priority = v
        }
        Row {
            width: parent.width
            spacing: 12
            topPadding: 4
            Column {
                width: (parent.width - 24) / 3
                Label {
                    text: "Memory limit (MB)"
                }
                Field {
                    id: memory
                    width: parent.width
                    placeholderText: "2048"
                    inputMethodHints: Qt.ImhDigitsOnly
                }
            }
            Column {
                width: (parent.width - 24) / 3
                Label {
                    text: "CPU limit (% of one)"
                }
                Field {
                    id: cpu
                    width: parent.width
                    placeholderText: "No cap"
                    inputMethodHints: Qt.ImhDigitsOnly
                }
            }
            Column {
                width: (parent.width - 24) / 3
                Label {
                    text: "Time limit (minutes)"
                }
                Field {
                    id: minutes
                    width: parent.width
                    text: "60"
                    inputMethodHints: Qt.ImhDigitsOnly
                }
            }
        }
        Text {
            visible: form.submitted && !!form.controller && !!form.controller.status
            width: parent.width
            wrapMode: Text.Wrap
            topPadding: 6
            text: form.controller ? form.controller.status : ""
            color: form.controller && form.controller.status.startsWith("Started") ? Theme.jade : Theme.antler
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
        Row {
            spacing: 10
            topPadding: 12
            Btn {
                objectName: "startAgent"
                kind: "primary"
                glyph: "play"
                text: form.controller && form.controller.busy ? "Starting…" : "Start agent"
                enabled: !!form.controller && !form.controller.busy && name.text.trim() !== ""
                onClicked: {
                    form.submitted = true;
                    form.controller.launch(name.text, form.harness, workspace.text, command.text, model.text, task.text, {
                        priority: form.priority,
                        memoryMiB: memory.text,
                        cpuPercent: cpu.text,
                        minutes: minutes.text
                    });
                }
            }
            Btn {
                text: "Cancel"
                onClicked: form.cancelled()
            }
        }
    }
    Connections {
        target: form.controller
        ignoreUnknownSignals: true
        function onLaunched(session) {
            if (form.visible && form.submitted) {
                name.text = "";
                task.text = "";
                form.started(session);
            }
        }
    }
}
