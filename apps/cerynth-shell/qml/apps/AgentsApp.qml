import QtQuick
import QtQuick.Controls.Basic

// Agents: everything running, waiting or finished on the left; the chosen
// agent, its resources and controls on the right; or a new agent.
Rectangle {
    id: app
    property Item desk: null
    property string selected: ""
    property string draftTask: ""
    property bool composing: false
    color: Theme.night
    radius: Theme.radiusWindow
    readonly property var sessions: desk ? desk.sessions : []
    readonly property var current: sessions.find(s => s.id === selected) || null
    readonly property var groups: [
        {
            label: "Needs you",
            rows: sessions.filter(s => s.state === "waiting_for_approval" || s.state === "paused" || (desk && desk.pending.some(p => p.session === s.id)))
        },
        {
            label: "Working",
            rows: sessions.filter(s => !["waiting_for_approval", "paused", "completed", "failed", "cancelled"].includes(s.state) && !(desk && desk.pending.some(p => p.session === s.id)))
        },
        {
            label: "Finished",
            rows: sessions.filter(s => ["completed", "failed", "cancelled"].includes(s.state))
        }
    ]
    onDraftTaskChanged: if (draftTask) {
        composing = true;
        form.prompt = draftTask.trim();
        if (form.prompt)
            form.harness = "opencode";
    }
    onSelectedChanged: if (selected)
        composing = false
    onCurrentChanged: if (desk && desk.backend && current)
        desk.backend.selectedSession = current.id
    // Show the first agent that needs the person, or the first one at all.
    onSessionsChanged: if (!selected && !composing && sessions.length) {
        const first = groups.find(g => g.rows.length);
        selected = first ? first.rows[0].id : sessions[0].id;
    }

    function ago(ms) {
        if (!ms)
            return "";
        const m = Math.round((Date.now() - ms) / 60000);
        return m < 1 ? "just now" : m < 60 ? m + " min ago" : Math.round(m / 60) + " h ago";
    }
    function harnessName(h) {
        return ({
                generic_pty: "Shell",
                opencode: "OpenCode",
                hermes: "Hermes",
                codex: "Codex",
                claude_code: "Claude Code",
                inference_probe: "Probe",
                acp: "ACP"
            })[h] || h;
    }

    // Left rail
    Rectangle {
        id: rail
        width: 300
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        color: Qt.rgba(0.11, 0.18, 0.2, 1)
        radius: Theme.radiusWindow
        Rectangle {
            anchors.right: parent.right
            width: parent.radius
            height: parent.height
            color: parent.color
        }
        Rectangle {
            anchors.right: parent.right
            width: 1
            height: parent.height
            color: Theme.hairline
        }
        Btn {
            id: newButton
            x: 16
            y: 16
            width: parent.width - 32
            kind: "primary"
            glyph: "plus"
            text: "New agent"
            onClicked: {
                app.composing = true;
                app.selected = "";
            }
        }
        ListView {
            id: list
            anchors.top: newButton.bottom
            anchors.topMargin: 12
            anchors.bottom: parent.bottom
            width: parent.width
            clip: true
            model: app.groups.filter(g => g.rows.length)
            spacing: 4
            delegate: Column {
                id: group
                required property var modelData
                width: list.width
                Text {
                    leftPadding: 20
                    topPadding: 10
                    bottomPadding: 6
                    text: group.modelData.label
                    color: Theme.mist
                    font.family: Theme.sans
                    font.pixelSize: Theme.small
                    font.weight: Font.DemiBold
                }
                Repeater {
                    model: group.modelData.rows
                    delegate: Rectangle {
                        id: row
                        required property var modelData
                        readonly property bool on: app.selected === modelData.id
                        x: 8
                        width: list.width - 16
                        height: 56
                        radius: Theme.radiusControl
                        color: on ? Qt.rgba(0.44, 0.72, 0.63, 0.14) : hover.hovered ? Qt.rgba(1, 1, 1, 0.04) : "transparent"
                        Rectangle {
                            x: 12
                            anchors.verticalCenter: parent.verticalCenter
                            width: 9
                            height: 9
                            radius: 4.5
                            color: app.desk && app.desk.pending.some(p => p.session === row.modelData.id) ? Theme.antler : Theme.stateColor(row.modelData.state)
                        }
                        Column {
                            x: 32
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - 44
                            spacing: 2
                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                text: row.modelData.spec.name
                                color: Theme.moon
                                font.family: Theme.sans
                                font.pixelSize: Theme.body
                                font.weight: row.on ? Font.DemiBold : Font.Medium
                            }
                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                text: Theme.stateLabel(row.modelData.state) + ",  " + app.harnessName(row.modelData.spec.harness) + ",  " + app.ago(row.modelData.updated_at_ms)
                                color: Theme.mist
                                font.family: Theme.sans
                                font.pixelSize: Theme.small
                            }
                        }
                        HoverHandler {
                            id: hover
                        }
                        TapHandler {
                            onTapped: app.selected = row.modelData.id
                        }
                    }
                }
            }
            Text {
                anchors.centerIn: parent
                visible: app.sessions.length === 0
                width: parent.width - 48
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: app.desk && app.desk.view && app.desk.view.stale ? "The agent service is not running. Start it with scripts/install-agent-runtime.sh." : "No agents yet. Start one to see it here and on the terrain."
                color: Theme.mist
                font.family: Theme.sans
                font.pixelSize: Theme.body
                lineHeight: 1.3
            }
        }
    }

    // Detail
    ScrollView {
        id: detail
        visible: !app.composing && !!app.current
        anchors.left: rail.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        contentWidth: availableWidth
        clip: true
        Column {
            x: 32
            width: detail.availableWidth - 64
            topPadding: 28
            bottomPadding: 28
            spacing: 18
            Column {
                spacing: 6
                width: parent.width
                Text {
                    width: parent.width
                    elide: Text.ElideRight
                    text: app.current ? app.current.spec.name : ""
                    color: Theme.moon
                    font.family: Theme.serif
                    font.pixelSize: 40
                }
                Row {
                    spacing: 10
                    Rectangle {
                        width: stateText.implicitWidth + 20
                        height: 26
                        radius: 13
                        color: Qt.rgba(1, 1, 1, 0.04)
                        border.color: app.current ? Theme.stateColor(app.current.state) : Theme.hairline
                        Text {
                            id: stateText
                            anchors.centerIn: parent
                            text: app.current ? Theme.stateLabel(app.current.state) : ""
                            color: app.current ? Theme.stateColor(app.current.state) : Theme.mist
                            font.family: Theme.sans
                            font.pixelSize: Theme.small
                            font.weight: Font.DemiBold
                        }
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: app.current ? app.harnessName(app.current.spec.harness) + ", started " + app.ago(app.current.created_at_ms) + ", sandbox " + (app.current.boundary || "").replace(/_/g, " ") : ""
                        color: Theme.mist
                        font.family: Theme.sans
                        font.pixelSize: Theme.small + 1
                    }
                }
            }
            Flow {
                width: parent.width
                spacing: 8
                readonly property bool ended: app.current && ["completed", "failed", "cancelled"].includes(app.current.state)
                readonly property bool paused: !!(app.current && app.desk && app.desk.guard && app.desk.guard.paused && app.desk.guard.paused[app.current.id])
                Btn {
                    glyph: "terminal"
                    text: "Terminal"
                    onClicked: app.desk.openApp("terminal", {
                        session: app.current.id
                    })
                }
                Btn {
                    visible: !!(app.desk && app.desk.guard) && !parent.ended
                    glyph: parent.paused ? "play" : "pause"
                    text: parent.paused ? "Resume" : "Pause"
                    onClicked: parent.paused ? app.desk.guard.resume(app.current.id) : app.desk.guard.pause(app.current.id)
                }
                Btn {
                    visible: !parent.ended
                    kind: stopConfirm ? "danger" : "quiet"
                    glyph: "stop"
                    property bool stopConfirm: false
                    text: stopConfirm ? "Stop it and its helpers" : "Stop"
                    onClicked: stopConfirm ? (app.desk.controller.stop(app.current.id), stopConfirm = false) : stopConfirm = true
                }
                Btn {
                    visible: parent.ended
                    glyph: "broom"
                    text: "Clean up"
                    onClicked: app.desk.controller.cleanup(app.current.id)
                }
                Btn {
                    visible: !!(app.desk && app.desk.pending.some(p => app.current && p.session === app.current.id))
                    kind: "attention"
                    glyph: "guard"
                    text: "Review request"
                    onClicked: app.desk.sheetOpen = true
                }
            }
            Text {
                visible: !!(app.desk && app.desk.controller && app.desk.controller.status)
                text: app.desk && app.desk.controller ? app.desk.controller.status : ""
                color: Theme.jade
                font.family: Theme.sans
                font.pixelSize: Theme.small + 1
            }
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.hairline
            }
            Text {
                text: "Resources"
                color: Theme.moon
                font.family: Theme.sans
                font.pixelSize: Theme.lead
                font.weight: Font.DemiBold
            }
            Grid {
                width: parent.width
                columns: 2
                columnSpacing: 28
                rowSpacing: 18
                readonly property var acc: app.desk && app.desk.view ? app.desk.view.accounting : null
                readonly property var budget: app.current ? app.current.budget || {} : {}
                Meter {
                    width: (parent.width - 28) / 2
                    label: "Memory"
                    detail: parent.acc ? Theme.bytes(parent.acc.memory_current_bytes) + " of " + Theme.bytes(parent.acc.memory_max_bytes) : "Not measured"
                    value: parent.acc && parent.acc.memory_max_bytes ? parent.acc.memory_current_bytes / parent.acc.memory_max_bytes : -1
                }
                Meter {
                    width: (parent.width - 28) / 2
                    label: "Tasks"
                    detail: parent.acc ? parent.acc.tasks_current + " of " + (parent.budget.tasks_max || "—") : "Not measured"
                    value: parent.acc && parent.budget.tasks_max ? parent.acc.tasks_current / parent.budget.tasks_max : -1
                    tone: Theme.heather
                }
                Column {
                    width: (parent.width - 28) / 2
                    spacing: 4
                    Text {
                        text: "Processor time"
                        color: Theme.mist
                        font.family: Theme.sans
                        font.pixelSize: Theme.small
                    }
                    Text {
                        text: parent.parent.acc && parent.parent.acc.cpu_stat ? (parent.parent.acc.cpu_stat.usage_usec / 1e6).toFixed(1) + " s" : "—"
                        color: Theme.moon
                        font.family: Theme.serif
                        font.pixelSize: 30
                    }
                }
                Column {
                    width: (parent.width - 28) / 2
                    spacing: 4
                    Text {
                        text: "Limits"
                        color: Theme.mist
                        font.family: Theme.sans
                        font.pixelSize: Theme.small
                    }
                    Text {
                        width: parent.width
                        wrapMode: Text.Wrap
                        text: Theme.bytes(parent.parent.budget.memory_max_bytes) + " memory, " + (parent.parent.budget.cpu_quota_micros_per_second ? Math.round(parent.parent.budget.cpu_quota_micros_per_second / 10000) + "% of a CPU" : "no CPU cap") + (parent.parent.budget.gpu_memory_bytes ? ", " + Theme.bytes(parent.parent.budget.gpu_memory_bytes) + " GPU" : "")
                        color: Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: Theme.body
                    }
                }
            }
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.hairline
            }
            Text {
                text: "Recent activity"
                color: Theme.moon
                font.family: Theme.sans
                font.pixelSize: Theme.lead
                font.weight: Font.DemiBold
            }
            Repeater {
                model: (app.desk && app.desk.view && app.desk.view.events ? app.desk.view.events : []).filter(e => app.current && e.session_id === app.current.id).slice(0, 8)
                delegate: Row {
                    id: event
                    required property var modelData
                    spacing: 12
                    Text {
                        width: 64
                        text: new Date(event.modelData.timestamp_ms).toLocaleTimeString(Qt.locale(), "HH:mm")
                        color: Theme.fog
                        font.family: Theme.sans
                        font.pixelSize: Theme.small + 1
                        font.features: {
                            "tnum": 1
                        }
                    }
                    Text {
                        text: (event.modelData.name || "").replace(/_/g, " ")
                        color: event.modelData.category === "security" ? Theme.antler : Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: Theme.small + 1
                    }
                }
            }
        }
    }

    // Empty right side
    Column {
        visible: !app.composing && !app.current
        anchors.centerIn: detail
        anchors.horizontalCenterOffset: rail.width / 2
        spacing: 14
        width: 360
        Icon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "agents"
            size: 48
            color: Theme.jade
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: "Choose an agent, or start a new one with a task."
            color: Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.body
        }
    }

    NewAgentForm {
        id: form
        visible: app.composing
        desk: app.desk
        anchors.left: rail.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        onStarted: id => app.selected = id
        onCancelled: app.composing = false
    }
    Connections {
        target: app.desk ? app.desk.controller : null
        ignoreUnknownSignals: true
        function onLaunched(session) {
            if (app.composing)
                app.selected = session;
        }
    }
}
