pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ApplicationWindow {
    id: root
    required property var backend
    property var guard: null
    property var controller: null
    readonly property var terminalStates: ["completed", "failed", "cancelled"]
    function isTerminal(session) {
        return !!session && root.terminalStates.includes(session.state);
    }
    function isPaused(id) {
        return !!root.guard && !!root.guard.paused && !!root.guard.paused[id];
    }
    function openTerminal() {
        if (root.controller && root.selected)
            root.navigate(6);
    }
    function togglePause() {
        if (!root.guard || root.guard.busy || !root.selected || root.isTerminal(root.selected))
            return;
        if (root.isPaused(root.selected.id))
            root.guard.resume(root.selected.id);
        else
            root.guard.pause(root.selected.id);
    }
    readonly property alias confirmation: decision
    onViewChanged: if (view && decision && decision.visible && decision.record && (view.stale || !(view.sessions || []).some(s => s.id === decision.record.session)))
        decision.reject()
    property bool prototypeMode: false
    readonly property int page: tabs.currentIndex
    function inspectSession(id: string) {
        filter.clear();
        backend.selectedSession = id;
        navigate(0);
        const index = sessions.model.findIndex(row => row.id === id);
        if (index >= 0) {
            sessions.currentIndex = index;
            sessions.positionViewAtIndex(index, ListView.Contain);
            sessions.forceActiveFocus();
        }
    }
    function navigate(index: int) {
        if (!decision.visible && !launcher.visible && !stopConfirm.visible && index >= 0 && index < tabs.count)
            tabs.setCurrentIndex(index);
    }
    Shortcut {
        sequence: "Ctrl+1"
        onActivated: root.navigate(0)
    }
    Shortcut {
        sequence: "Ctrl+2"
        onActivated: root.navigate(1)
    }
    Shortcut {
        sequence: "Ctrl+3"
        onActivated: root.navigate(2)
    }
    Shortcut {
        sequence: "Ctrl+4"
        onActivated: root.navigate(3)
    }
    Shortcut {
        sequence: "Ctrl+5"
        onActivated: root.navigate(4)
    }
    Shortcut {
        sequence: "Ctrl+6"
        onActivated: root.navigate(5)
    }
    Shortcut {
        sequence: "Ctrl+7"
        onActivated: root.navigate(6)
    }
    Shortcut {
        sequence: "Ctrl+N"
        enabled: !!root.controller && !root.view.stale
        onActivated: launcher.open()
    }
    Shortcut {
        sequence: "Ctrl+T"
        enabled: !!root.controller && !!root.selected
        onActivated: root.openTerminal()
    }
    Shortcut {
        sequence: "Ctrl+Shift+X"
        enabled: !!root.controller && !!root.selected && !root.isTerminal(root.selected)
        onActivated: stopConfirm.ask(root.selected)
    }
    Shortcut {
        sequence: "Ctrl+Shift+P"
        enabled: !!root.guard && !!root.selected
        onActivated: root.togglePause()
    }
    Shortcut {
        sequence: "Ctrl+R"
        enabled: !root.backend.refreshing
        onActivated: root.backend.refresh()
    }
    width: 1120
    height: 760
    visible: true
    title: "Cerynth"
    readonly property bool compact: width < 880
    readonly property color ink: "#f0f6fb"
    readonly property color muted: "#adc2d6"
    readonly property color accent: "#74e3cb"
    readonly property color surface: "#172432"
    readonly property color caution: "#ffc879"
    readonly property string connection: prototypeMode ? "Demo" : view.stale ? (view.agentError ? "Offline" : "Connecting") : "Live"
    readonly property var pages: ["Home", "Timeline", "Models", "Approvals", "Agents", "Compare", "Terminal"]
    minimumWidth: 400
    minimumHeight: 500
    font.family: "DejaVu Sans"
    font.pixelSize: 14
    color: "#0c1520"
    palette.window: color
    palette.base: surface
    palette.button: "#21364b"
    palette.text: ink
    palette.windowText: ink
    palette.buttonText: ink
    palette.highlight: "#245665"
    palette.highlightedText: ink
    component Caption: Label {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        color: root.muted
    }
    readonly property var view: root.backend.data
    readonly property var selected: (view.sessions || []).find(s => s.id === root.backend.selectedSession) || null
    readonly property var peer: (view.sessions || []).find(s => s.id === root.backend.peerSession && s.id !== root.backend.selectedSession) || null
    function ratio(used, limit) {
        return Number.isSafeInteger(used) && used >= 0 && Number.isSafeInteger(limit) && limit > 0 ? (used / limit * 100).toFixed(1) + "% of kernel maximum" : "Ratio unavailable";
    }
    function delta(a, b) {
        if (!Number.isSafeInteger(a) || !Number.isSafeInteger(b) || a < 0 || b < 0)
            return "RAM difference unavailable";
        return "RAM A − B   " + (a === b ? "" : (a > b ? "+" : "−")) + bytes(Math.abs(a - b));
    }
    function whenRecorded(ms) {
        return Number.isSafeInteger(ms) && ms >= 0 && ms <= 8640000000000000 ? new Date(ms).toISOString() : "Unavailable";
    }
    function count(list) {
        return list ? list.length : 0;
    }
    function flag(v, yes, no) {
        return typeof v === "boolean" ? (v ? yes : no) : "Unavailable";
    }
    function quantity(v, unit = "") {
        return Number.isSafeInteger(v) && v >= 0 ? v + unit : "Unavailable";
    }
    function cpuTime(v) {
        return Number.isSafeInteger(v) && v >= 0 ? (v / 1000000).toFixed(3) + " s cumulative" : "Unavailable";
    }
    function bytes(value) {
        if (!Number.isSafeInteger(value) || value < 0)
            return "Unavailable";
        if (value > 0 && value < 104858)
            return value + " B";
        return (value / 1048576).toFixed(1) + " MiB";
    }
    header: ToolBar {
        implicitHeight: 62
        background: Rectangle {
            color: root.surface
        }
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 18
            anchors.rightMargin: 18
            spacing: 12
            Rectangle {
                implicitWidth: 4
                implicitHeight: 22
                radius: 2
                color: root.accent
            }
            Label {
                text: root.compact ? "Cerynth" : "Cerynth Agent Desktop"
                font.pixelSize: 18
                font.bold: true
                color: root.ink
                Layout.fillWidth: true
            }
            Label {
                objectName: "connection"
                text: root.connection
                color: root.view.stale ? root.caution : root.accent
                Accessible.name: "Service " + text
            }
            Button {
                text: root.prototypeMode ? "Simulate" : "Refresh"
                Accessible.description: root.prototypeMode ? "Simulate a change with Ctrl+R" : "Refresh data with Ctrl+R"
                implicitHeight: 34
                horizontalPadding: 12
                enabled: !root.backend.refreshing
                onClicked: root.backend.refresh()
            }
        }
    }
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: root.compact ? 12 : 24
        spacing: 14
        Caption {
            visible: root.prototypeMode
            text: "Synthetic preview. Select a session or simulate a state change. No services are connected."
            color: root.caution
        }
        Caption {
            visible: !!root.view.stale
            color: root.caution
            text: root.view.agentError ? "Service unavailable. Reconnecting automatically." : "Connecting to the local agent service…"
        }
        ComboBox {
            objectName: "pageSelector"
            implicitHeight: 34
            visible: root.compact
            Layout.fillWidth: true
            model: root.pages
            currentIndex: root.page
            Accessible.name: "View"
            onActivated: index => root.navigate(index)
        }
        TabBar {
            id: tabs
            visible: !root.compact
            Layout.fillWidth: true
            spacing: 6
            background: Item {}
            Repeater {
                model: root.pages
                TabButton {
                    id: tab
                    required property string modelData
                    required property int index
                    text: modelData
                    focusPolicy: Qt.StrongFocus
                    implicitHeight: 44
                    Accessible.name: text
                    Accessible.description: "Ctrl+" + (index + 1)
                    contentItem: Label {
                        text: tab.text
                        color: tab.checked ? root.accent : root.muted
                        font.bold: tab.checked
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        radius: 6
                        color: tab.checked ? "#153c42" : root.surface
                        border.width: tab.visualFocus ? 2 : 0
                        border.color: root.accent
                    }
                }
            }
        }
        StackLayout {
            currentIndex: tabs.currentIndex
            Layout.fillWidth: true
            Layout.fillHeight: true
            GridLayout {
                columns: root.compact ? 1 : 2
                ColumnLayout {
                    Layout.preferredWidth: root.compact ? 320 : 390
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 0
                    RowLayout {
                        Layout.fillWidth: true
                        Caption {
                            objectName: "homeSummary"
                            readonly property var all: root.view.sessions || []
                            text: all.filter(s => !root.isTerminal(s)).length + " active  ·  " + (root.guard ? root.guard.items.length : all.filter(s => s.state === "waiting_for_approval").length) + " awaiting approval  ·  " + all.filter(s => s.state === "failed").length + " failed" + (root.guard && root.guard.paused ? "  ·  " + Object.keys(root.guard.paused).length + " paused" : "")
                            maximumLineCount: 2
                        }
                        Button {
                            objectName: "newAgent"
                            text: "New agent"
                            visible: !!root.controller
                            enabled: !!root.controller && !root.controller.busy && !root.view.stale
                            Accessible.description: "Start a managed agent session with Ctrl+N"
                            onClicked: launcher.open()
                        }
                    }
                    TextField {
                        id: filter
                        objectName: "sessionSearch"
                        Layout.fillWidth: true
                        placeholderText: "Filter by name, ID or state"
                        placeholderTextColor: root.muted
                        color: root.ink
                        implicitHeight: 34
                        leftPadding: 10
                        background: Rectangle {
                            radius: 6
                            color: root.surface
                            border.color: filter.activeFocus ? root.accent : "#496079"
                        }
                        Accessible.name: placeholderText
                        maximumLength: 128
                        selectByMouse: true
                        Keys.onDownPressed: sessions.forceActiveFocus()
                        Keys.onEscapePressed: clear()
                    }
                    Caption {
                        visible: !!root.view.incompleteSessions
                        text: "Some records could not be displayed."
                        color: root.caution
                    }
                    ListView {
                        id: sessions
                        objectName: "sessionList"
                        Layout.minimumHeight: 84
                        Layout.preferredHeight: root.compact ? 174 : 400
                        clip: true
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 6
                        keyNavigationEnabled: true
                        activeFocusOnTab: true
                        model: (root.view.sessions || []).filter(s => (s.spec.name + " " + s.id + " " + s.state).toLowerCase().includes(filter.text.trim().toLowerCase()))
                        ScrollBar.vertical: ScrollBar {}
                        function chooseIndex(i: int) {
                            if (i < 0 || i >= count)
                                return;
                            currentIndex = i;
                            root.backend.selectedSession = model[i].id;
                        }
                        Keys.onReturnPressed: chooseIndex(currentIndex)
                        Keys.onSpacePressed: chooseIndex(currentIndex)
                        delegate: ItemDelegate {
                            id: row
                            required property var modelData
                            required property int index
                            width: sessions.width - 12
                            height: 84
                            onClicked: sessions.chooseIndex(index)
                            Accessible.name: modelData.spec.name + ", " + modelData.state
                            highlighted: root.backend.selectedSession === modelData.id
                            background: Rectangle {
                                color: row.highlighted ? "#153c42" : root.surface
                                radius: 8
                                border.color: root.accent
                                border.width: row.visualFocus || (sessions.activeFocus && row.ListView.isCurrentItem) ? 2 : (row.highlighted ? 1 : 0)
                            }
                            contentItem: Column {
                                spacing: 5
                                Label {
                                    width: parent.width
                                    text: row.modelData.spec.name
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: root.ink
                                    font.bold: true
                                }
                                Label {
                                    width: parent.width
                                    text: row.modelData.state + "  ·  " + row.modelData.spec.harness
                                    textFormat: Text.PlainText
                                    color: root.accent
                                    elide: Text.ElideRight
                                }
                                Label {
                                    width: parent.width
                                    text: row.modelData.boundary
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: root.muted
                                }
                            }
                        }
                        Label {
                            anchors.centerIn: parent
                            visible: sessions.count === 0
                            text: root.view.stale ? root.connection : (filter.text ? "No matching sessions" : "No managed sessions")
                            color: root.muted
                        }
                    }
                }
                ScrollView {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 0
                    objectName: "sessionDetails"
                    Layout.preferredHeight: root.compact ? 200 : 400
                    Layout.minimumHeight: 80
                    Layout.preferredWidth: 500
                    clip: true
                    contentWidth: availableWidth
                    ColumnLayout {
                        width: parent.width
                        spacing: 12
                        Caption {
                            text: root.selected ? root.selected.spec.name : "Session details"
                            font.pixelSize: 21
                            font.bold: true
                            color: root.ink
                        }
                        Caption {
                            visible: !root.selected
                            text: "Choose a session to see its state and measured usage."
                        }
                        Caption {
                            visible: !!root.selected
                            text: root.selected ? root.selected.state + "  ·  " + root.selected.boundary + "  ·  " + root.selected.spec.harness : ""
                            color: root.accent
                        }
                        Caption {
                            visible: !!root.selected
                            text: root.selected ? root.selected.id : ""
                            font.family: "DejaVu Sans Mono"
                            font.pixelSize: 12
                        }
                        Caption {
                            visible: !!root.selected
                            text: root.selected ? "Created  " + root.whenRecorded(root.selected.created_at_ms) + "\nUpdated  " + root.whenRecorded(root.selected.updated_at_ms) : ""
                        }
                        Caption {
                            objectName: "pausedState"
                            visible: !!root.selected && root.isPaused(root.selected.id)
                            text: root.selected && root.isPaused(root.selected.id) ? root.guard.paused[root.selected.id] + ". Guard denies its actions until resumed." : ""
                            color: root.caution
                        }
                        Flow {
                            objectName: "sessionActions"
                            visible: !!root.selected && (!!root.controller || !!root.guard)
                            Layout.fillWidth: true
                            spacing: 8
                            Button {
                                objectName: "openTerminal"
                                text: "Terminal"
                                visible: !!root.controller
                                Accessible.description: "Open the agent terminal with Ctrl+T"
                                onClicked: root.openTerminal()
                            }
                            Button {
                                objectName: "pauseSession"
                                text: root.selected && root.isPaused(root.selected.id) ? "Resume" : "Pause"
                                visible: !!root.guard
                                enabled: !!root.guard && !root.guard.busy && !root.isTerminal(root.selected)
                                Accessible.description: "Pause or resume with Ctrl+Shift+P"
                                onClicked: root.togglePause()
                            }
                            Button {
                                objectName: "stopSession"
                                text: "Stop"
                                visible: !!root.controller && !root.isTerminal(root.selected)
                                enabled: !!root.controller && !root.controller.busy
                                Accessible.description: "Stop the session and its children with Ctrl+Shift+X"
                                onClicked: stopConfirm.ask(root.selected)
                            }
                            Button {
                                objectName: "cleanupSession"
                                text: "Clean up"
                                visible: !!root.controller && root.isTerminal(root.selected)
                                enabled: !!root.controller && !root.controller.busy
                                onClicked: root.controller.cleanup(root.selected.id)
                            }
                        }
                        Caption {
                            objectName: "controlStatus"
                            visible: !!root.controller && root.controller.status !== ""
                            text: root.controller ? root.controller.status : ""
                            color: root.accent
                        }
                        Caption {
                            visible: !!root.guard && root.guard.status !== "" && !!root.selected
                            text: root.guard ? root.guard.status : ""
                        }
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: 1
                            color: "#314354"
                        }
                        Caption {
                            text: "Resources"
                            color: root.ink
                            font.pixelSize: 20
                            font.bold: true
                        }
                        Caption {
                            text: root.view.updatedAt ? "Sampled  " + root.view.updatedAt : "Waiting for a sample"
                        }
                        Caption {
                            text: "Nested accounting  ·  " + root.flag(root.view.resources?.hierarchy_enabled, "enabled", "disabled")
                        }
                        Caption {
                            text: "Pressure  ·  " + root.flag(root.view.resources?.pressure_blocks_new_work, "new work queued", "no block reported")
                        }
                        Caption {
                            visible: !!root.selected
                            text: root.view.accounting ? "Kernel accounting" : (root.backend.refreshing && !root.view.accountingUnavailable ? "Loading kernel accounting…" : "Kernel accounting unavailable")
                            color: root.view.accounting ? root.accent : root.caution
                        }
                        Caption {
                            visible: !!root.view.accounting
                            text: "RAM  ·  " + root.bytes(root.view.accounting?.memory_current_bytes) + "    Peak  ·  " + root.bytes(root.view.accounting?.memory_peak_bytes) + "\nKernel maximum  ·  " + root.bytes(root.view.accounting?.memory_max_bytes)
                        }
                        Caption {
                            visible: !!root.view.accounting
                            text: "CPU time  ·  " + root.cpuTime(root.view.accounting?.cpu_stat?.usage_usec) + "    Tasks  ·  " + root.quantity(root.view.accounting?.tasks_current)
                        }
                        Caption {
                            text: !root.view.inference ? "Inference coordinator unavailable" : "Inference  ·  " + root.quantity(root.view.inference.active_requests) + " active, " + root.quantity(root.view.inference.admitted_and_waiting_requests) + " admitted or waiting\nResidency holds  ·  " + root.quantity(root.view.inference.model_residency_holds)
                        }
                        Button {
                            visible: !!root.selected
                            text: "View timeline"
                            onClicked: root.navigate(1)
                        }
                        Item {
                            Layout.fillHeight: true
                        }
                    }
                }
            }
            ColumnLayout {
                Caption {
                    color: root.ink
                    font.bold: true
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    text: root.selected ? root.selected.spec.name + "  ·  Session events" : "All visible sessions"
                }
                Caption {
                    text: root.view.eventsPartial ? "Partial history. Some records were omitted or have expired." : "Recent events in collection order, sequenced per session"
                    color: root.view.eventsPartial ? root.caution : root.muted
                }
                Button {
                    text: "Show all sessions"
                    visible: !!root.selected
                    onClicked: root.backend.selectedSession = ""
                }
                ListView {
                    id: timeline
                    objectName: "timeline"
                    function inspectCurrent() {
                        if (currentIndex >= 0 && currentIndex < count)
                            root.inspectSession(model[currentIndex].session_id);
                    }
                    Keys.onReturnPressed: inspectCurrent()
                    Keys.onSpacePressed: inspectCurrent()
                    clip: true
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 6
                    activeFocusOnTab: true
                    keyNavigationEnabled: true
                    model: (root.view.events || []).filter(e => !root.backend.selectedSession || e.session_id === root.backend.selectedSession)
                    ScrollBar.vertical: ScrollBar {}
                    delegate: ItemDelegate {
                        id: eventRow
                        required property var modelData
                        width: timeline.width - 14
                        Accessible.name: eventText.text
                        onClicked: root.inspectSession(modelData.session_id)
                        background: Rectangle {
                            radius: 6
                            color: root.surface
                            border.color: eventRow.visualFocus || (timeline.activeFocus && eventRow.ListView.isCurrentItem) ? root.accent : root.surface
                        }
                        contentItem: Label {
                            id: eventText
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            readonly property var record: eventRow.modelData
                            text: (record.category === "diagnostic" ? "History gap" : "#" + record.sequence + "  ·  " + record.category + "  ·  " + record.name + "  ·  " + record.attributes.source + "\n" + root.whenRecorded(record.timestamp_ms)) + "  ·  " + record.session_id
                            color: record.category === "diagnostic" || record.category === "security" ? root.caution : root.ink
                        }
                    }
                    Label {
                        anchors.centerIn: parent
                        visible: timeline.count === 0
                        text: root.view.stale ? root.connection : "No events in this view"
                        color: root.muted
                    }
                }
            }
            ColumnLayout {
                Caption {
                    text: "Models"
                    font.pixelSize: 20
                    font.bold: true
                    color: root.ink
                }
                Caption {
                    objectName: "models"
                    text: root.view.models ? (root.view.models.length ? root.view.models.map(m => m.name + "  ·  " + root.bytes(m.size) + " on disk").join("\n") : "No local models installed") : root.view.modelsError ? "Model backend unavailable: " + root.view.modelsError : "Waiting for the model backend"
                    color: root.view.models ? root.ink : root.caution
                }
                Caption {
                    objectName: "harnesses"
                    visible: !!root.view.adapters
                    text: "Harnesses\n" + (root.view.adapters || []).map(a => a.name + "  ·  " + (a.installed ? "installed" + (a.version && a.version !== "[redacted]" ? " " + a.version : "") + (a.authentication && a.authentication !== "[redacted]" ? "  ·  " + a.authentication : "") : "not installed")).join("\n")
                }
                Caption {
                    text: !root.view.inference ? "Inference coordinator unavailable" : "Inference  ·  " + root.quantity(root.view.inference.active_requests) + " active, " + root.quantity(root.view.inference.admitted_and_waiting_requests) + " waiting  ·  " + root.quantity(root.view.inference.model_residency_holds) + " residency holds"
                }
                Caption {
                    text: "GPU admission is cooperative. Device usage covers the whole GPU. A request does not reserve a hardware partition."
                    color: root.caution
                }
                Caption {
                    text: "Admission pressure  ·  " + root.flag(root.view.gpuPressureBlocked, "blocked", "clear")
                }
                Caption {
                    visible: !!root.view.gpuPartial
                    color: root.caution
                    text: "Showing a limited device and job list."
                }
                ListView {
                    id: gpu
                    objectName: "gpu"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 8
                    activeFocusOnTab: true
                    ScrollBar.vertical: ScrollBar {}
                    model: (root.view.devices || []).concat(root.view.jobs || [])
                    delegate: Label {
                        required property var modelData
                        width: gpu.width - 12
                        textFormat: Text.PlainText
                        color: root.ink
                        wrapMode: Text.Wrap
                        text: modelData.request ? modelData.state + "  ·  " + root.bytes(modelData.request.memory_bytes) + " requested  ·  Priority " + (modelData.request.priority ?? "Unavailable") + "\n" + modelData.request.session_id : modelData.name + "  ·  " + root.bytes(modelData.used_bytes) + " / " + root.bytes(modelData.total_bytes) + "  ·  " + root.quantity(modelData.utilization_percent, "%")
                    }
                    Label {
                        anchors.centerIn: parent
                        objectName: "gpuState"
                        visible: gpu.count === 0
                        text: root.view.gpuUnavailable || root.view.stale ? "GPU data unavailable" : "No devices or jobs reported"
                        color: root.muted
                    }
                }
            }
            ColumnLayout {
                id: review
                property double now: Date.now() / 1000
                function current(item) {
                    return !root.view.stale && !!root.guard && !root.guard.busy && item.expires > now && (root.view.sessions || []).some(s => s.id === item.session);
                }
                Timer {
                    interval: 500
                    repeat: true
                    running: review.visible
                    onTriggered: review.now = Date.now() / 1000
                }
                onVisibleChanged: {
                    if (visible && root.guard) {
                        now = Date.now() / 1000;
                        root.guard.refresh();
                    }
                }
                Caption {
                    text: "Pending approvals"
                    font.pixelSize: 20
                    font.bold: true
                    color: root.ink
                }
                Caption {
                    objectName: "approvalState"
                    text: root.prototypeMode ? "Approvals are off in the synthetic preview." : !root.guard ? "Approvals are off. Connect a private Guard directory at startup to review requests." : root.view.stale ? "Waiting for the owner service before showing requests." : root.guard.status
                    color: root.caution
                }
                Button {
                    text: "Check requests"
                    visible: !!root.guard
                    enabled: !!root.guard && !root.guard.busy
                    onClicked: root.guard.refresh()
                }
                ListView {
                    id: pending
                    objectName: "pending"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 10
                    model: root.guard && !root.view.stale ? root.guard.items.filter(r => (root.view.sessions || []).some(s => s.id === r.session)) : []
                    ScrollBar.vertical: ScrollBar {}
                    delegate: Pane {
                        id: requestRow
                        required property var modelData
                        width: pending.width - 14
                        background: Rectangle {
                            color: root.surface
                            radius: 8
                        }
                        ColumnLayout {
                            width: parent.width
                            Caption {
                                text: requestRow.modelData.action
                                font.bold: true
                                color: root.ink
                            }
                            Caption {
                                text: "Session  " + requestRow.modelData.session + "\nRequest  " + requestRow.modelData.id
                            }
                            Caption {
                                text: requestRow.modelData.risk + " risk  ·  " + (review.now >= requestRow.modelData.expires ? "Expired" : "Expires " + root.whenRecorded(requestRow.modelData.expires * 1000))
                                color: root.caution
                            }
                            Caption {
                                visible: !requestRow.modelData.clear
                                text: "Full details are unavailable here. Review in Guard to approve."
                            }
                            Caption {
                                objectName: "requestArgs"
                                visible: !!requestRow.modelData.args
                                text: requestRow.modelData.args || ""
                                font.family: "DejaVu Sans Mono"
                                font.pixelSize: 12
                                color: root.ink
                            }
                            Caption {
                                visible: !!requestRow.modelData.task
                                text: "Task  " + (requestRow.modelData.task || "")
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                ComboBox {
                                    id: scopePicker
                                    objectName: "scope"
                                    implicitHeight: 34
                                    Layout.preferredWidth: 190
                                    visible: !!requestRow.modelData.scopable
                                    Accessible.name: "Approval scope"
                                    textRole: "label"
                                    valueRole: "value"
                                    model: [
                                        {
                                            label: "Only this action",
                                            value: "once"
                                        },
                                        {
                                            label: "This task",
                                            value: "task"
                                        },
                                        {
                                            label: "This session",
                                            value: "session"
                                        }
                                    ].filter(o => o.value !== "task" || !!requestRow.modelData.task)
                                }
                                Button {
                                    objectName: "deny"
                                    text: "Deny"
                                    enabled: review.current(requestRow.modelData)
                                    onClicked: decision.ask(requestRow.modelData, "deny")
                                }
                                Button {
                                    objectName: "approve"
                                    text: scopePicker.visible && scopePicker.currentValue !== "once" ? "Approve…" : "Approve once"
                                    enabled: review.current(requestRow.modelData) && requestRow.modelData.clear
                                    onClicked: decision.ask(requestRow.modelData, "approve", scopePicker.visible ? scopePicker.currentValue : "once")
                                }
                            }
                        }
                    }
                }
                Caption {
                    visible: !!root.guard
                    text: "Standing grants"
                    font.bold: true
                    color: root.ink
                }
                Caption {
                    visible: !!root.guard && (root.guard.grants || []).length === 0
                    text: "None. Approvals for a task or session appear here until they expire or are revoked."
                }
                ListView {
                    id: grantList
                    objectName: "grants"
                    visible: !!root.guard && count > 0
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.min(contentHeight, 150)
                    clip: true
                    spacing: 6
                    model: root.guard ? root.guard.grants || [] : []
                    ScrollBar.vertical: ScrollBar {}
                    delegate: RowLayout {
                        id: grantRow
                        required property var modelData
                        width: grantList.width - 14
                        Caption {
                            text: grantRow.modelData.kind + "  ·  " + grantRow.modelData.target + "  ·  " + grantRow.modelData.scope + "\nUsed " + grantRow.modelData.uses + " times  ·  Expires " + root.whenRecorded(grantRow.modelData.expires * 1000)
                            color: root.ink
                        }
                        Button {
                            objectName: "revokeGrant"
                            text: "Revoke"
                            enabled: !root.guard.busy
                            onClicked: root.guard.revokeGrant(grantRow.modelData.id)
                        }
                    }
                }
            }
            ColumnLayout {
                Caption {
                    text: "Agent hierarchy"
                    font.pixelSize: 20
                    font.bold: true
                    color: root.ink
                }
                Caption {
                    text: "Choose an agent to inspect its session. Indentation shows up to six levels."
                }
                ListView {
                    id: agents
                    objectName: "agents"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 6
                    model: root.view.agents || []
                    activeFocusOnTab: true
                    keyNavigationEnabled: true
                    ScrollBar.vertical: ScrollBar {}
                    Keys.onReturnPressed: if (currentIndex >= 0 && currentIndex < count) {
                        root.inspectSession(model[currentIndex].id);
                    }
                    delegate: ItemDelegate {
                        id: agent
                        required property var modelData
                        width: agents.width - 14
                        leftPadding: 12 + Math.min(6, modelData.depth) * 16
                        onClicked: root.inspectSession(modelData.id)
                        Accessible.name: agentLabel.text
                        background: Rectangle {
                            color: root.surface
                            radius: 6
                            border.color: agent.visualFocus || (agents.activeFocus && agent.ListView.isCurrentItem) ? root.accent : root.surface
                        }
                        contentItem: Label {
                            id: agentLabel
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            readonly property var node: agent.modelData
                            text: (node.depth ? "↳  " : "") + node.name + "  ·  " + node.state + "  ·  Level " + node.depth + "\n" + node.id + (node.missing ? "\nParent unavailable" : (node.parentId ? "\nParent  " + node.parentId : "")) + (node.cycle ? "\nCycle in ancestry" : "")
                            color: node.cycle || node.missing ? root.caution : root.ink
                        }
                    }
                    Label {
                        anchors.centerIn: parent
                        visible: agents.count === 0
                        text: root.view.stale ? root.connection : "No visible agents"
                        color: root.muted
                    }
                }
            }
            ColumnLayout {
                Caption {
                    text: "Compare sessions"
                    font.pixelSize: 20
                    font.bold: true
                    color: root.ink
                }
                Caption {
                    text: "Samples come from the same refresh. Nested totals can overlap."
                }
                GridLayout {
                    columns: root.compact ? 1 : 2
                    Layout.fillWidth: true
                    Repeater {
                        model: 2
                        ComboBox {
                            id: picker
                            objectName: index ? "sessionB" : "sessionA"
                            implicitHeight: 34
                            required property int index
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            Layout.preferredWidth: 320
                            Accessible.name: index ? "Session B" : "Session A"
                            enabled: !index || !!root.selected
                            model: (root.view.sessions || []).filter(s => !picker.index || s.id !== root.backend.selectedSession)
                            currentIndex: model.findIndex(s => s.id === (picker.index ? root.backend.peerSession : root.backend.selectedSession))
                            displayText: (index ? "B   " : "A   ") + (currentIndex < 0 || currentIndex >= model.length ? "Choose session" : model[currentIndex].spec.name + "  ·  " + model[currentIndex].id.slice(0, 8))
                            contentItem: Label {
                                text: picker.displayText
                                leftPadding: 10
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                rightPadding: 26
                                color: root.ink
                                verticalAlignment: Text.AlignVCenter
                            }
                            delegate: ItemDelegate {
                                id: option
                                required property var modelData
                                required property int index
                                width: picker.width
                                highlighted: picker.highlightedIndex === index
                                Accessible.name: modelData.spec.name + "  ·  " + modelData.id
                                contentItem: Label {
                                    text: option.modelData.spec.name + "  ·  " + option.modelData.id
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: root.ink
                                }
                            }
                            onActivated: i => {
                                if (index)
                                    root.backend.peerSession = model[i].id;
                                else
                                    root.backend.selectedSession = model[i].id;
                            }
                        }
                    }
                }
                Caption {
                    visible: root.count(root.view.sessions) < 2
                    text: "Two visible sessions are needed for comparison."
                    color: root.caution
                }
                ScrollView {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentWidth: availableWidth
                    clip: true
                    ColumnLayout {
                        width: parent.width
                        spacing: 10
                        Caption {
                            objectName: "ramDifference"
                            text: root.delta(root.view.accounting?.memory_current_bytes, root.view.peerAccounting?.memory_current_bytes)
                            color: root.accent
                            font.bold: true
                        }
                        GridLayout {
                            columns: root.compact ? 1 : 2
                            Layout.fillWidth: true
                            Repeater {
                                model: 2
                                Pane {
                                    id: sample
                                    required property int index
                                    readonly property var session: index ? root.peer : root.selected
                                    readonly property var metrics: index ? root.view.peerAccounting : root.view.accounting
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    Layout.preferredWidth: 320
                                    background: Rectangle {
                                        color: root.surface
                                        radius: 8
                                    }
                                    ColumnLayout {
                                        width: parent.width
                                        spacing: 10
                                        Caption {
                                            text: (sample.index ? "B   " : "A   ") + (sample.session ? sample.session.spec.name : "No selection")
                                            color: root.ink
                                            font.bold: true
                                        }
                                        Caption {
                                            text: sample.session?.id || ""
                                            visible: !!sample.session
                                        }
                                        Caption {
                                            text: "Kernel accounting"
                                            color: root.accent
                                        }
                                        Caption {
                                            text: "RAM  " + root.bytes(sample.metrics?.memory_current_bytes) + " / " + root.bytes(sample.metrics?.memory_max_bytes) + "\n" + root.ratio(sample.metrics?.memory_current_bytes, sample.metrics?.memory_max_bytes)
                                        }
                                        Caption {
                                            text: "CPU  " + root.cpuTime(sample.metrics?.cpu_stat?.usage_usec) + "\nTasks  " + root.quantity(sample.metrics?.tasks_current)
                                        }
                                        Caption {
                                            text: "Requested budgets"
                                            color: root.accent
                                        }
                                        Caption {
                                            text: "RAM  " + root.bytes(sample.session?.budget?.memory_max_bytes) + "\nCPU  " + root.quantity(sample.session?.budget?.cpu_quota_micros_per_second, " µs/s") + "\nTasks  " + root.quantity(sample.session?.budget?.tasks_max)
                                        }
                                        Caption {
                                            text: "GPU memory (cooperative)  " + root.bytes(sample.session?.budget?.gpu_memory_bytes)
                                            color: root.caution
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            ColumnLayout {
                id: terminalPage
                objectName: "terminalPage"
                // Attach only while this page is shown, to the selected session.
                readonly property string target: visible && !!root.controller && !!root.selected ? root.selected.id : ""
                onTargetChanged: {
                    if (!root.controller)
                        return;
                    if (target)
                        root.controller.attach(target);
                    else
                        root.controller.detach();
                }
                Caption {
                    text: root.selected ? root.selected.spec.name + "  ·  Terminal" : "Agent terminal"
                    font.pixelSize: 20
                    font.bold: true
                    color: root.ink
                }
                Caption {
                    objectName: "terminalState"
                    text: !root.controller ? "Session control is off. Start Cerynth with --control to use the terminal." : !root.selected ? "Choose a session on Home, then return here with Ctrl+7." : root.controller.terminalStatus + (root.isTerminal(root.selected) ? "  ·  Session ended; output is read-only." : "")
                    color: root.controller && root.selected ? root.muted : root.caution
                }
                ScrollView {
                    id: terminalScroll
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    TextArea {
                        id: terminalText
                        objectName: "terminalOutput"
                        readOnly: true
                        textFormat: TextEdit.PlainText
                        wrapMode: TextEdit.WrapAnywhere
                        font.family: "DejaVu Sans Mono"
                        font.pixelSize: 13
                        color: root.ink
                        selectByMouse: true
                        text: root.controller ? root.controller.terminal : ""
                        onTextChanged: cursorPosition = length
                        Accessible.name: "Terminal output"
                        background: Rectangle {
                            color: "#070d14"
                            radius: 6
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    enabled: !!root.controller && !!root.selected && !root.isTerminal(root.selected)
                    TextField {
                        id: terminalInput
                        objectName: "terminalInput"
                        Layout.fillWidth: true
                        placeholderText: "Type input for the agent and press Return"
                        placeholderTextColor: root.muted
                        color: root.ink
                        font.family: "DejaVu Sans Mono"
                        maximumLength: 4096
                        implicitHeight: 34
                        leftPadding: 10
                        background: Rectangle {
                            radius: 6
                            color: root.surface
                            border.color: terminalInput.activeFocus ? root.accent : "#496079"
                        }
                        Accessible.name: placeholderText
                        onAccepted: {
                            root.controller.send(text);
                            clear();
                        }
                    }
                    Button {
                        text: "Send"
                        onClicked: terminalInput.accepted()
                    }
                    Button {
                        objectName: "interrupt"
                        text: "Ctrl+C"
                        Accessible.description: "Send an interrupt to the agent"
                        onClicked: root.controller.interrupt()
                    }
                }
            }
        }
        Caption {
            text: (root.guard ? "Guard connected: approvals, grants and pause." : "Guard not connected.") + "  " + (root.controller ? "Session control on: launch, stop and terminal." : "Session controls are read-only.")
        }
    }
    Dialog {
        id: launcher
        objectName: "launcher"
        parent: root.contentItem
        anchors.centerIn: parent
        modal: true
        focus: true
        width: Math.min(560, root.width - 24)
        title: "Start a managed agent"
        readonly property bool pty: fieldHarness.currentText === "generic_pty"
        property bool submitted: false
        onOpened: {
            submitted = false;
            fieldName.forceActiveFocus();
            if (!fieldWorkspace.text && root.controller)
                fieldWorkspace.text = root.controller.defaultWorkspace;
        }
        contentItem: ColumnLayout {
            Caption {
                text: "agentd runs the session in its sandbox and registers it with Guard. Budgets and policy come from the daemons."
            }
            TextField {
                id: fieldName
                objectName: "launchName"
                Layout.fillWidth: true
                placeholderText: "Name, for example Repository review"
                maximumLength: 256
                color: root.ink
                placeholderTextColor: root.muted
                Accessible.name: "Session name"
            }
            ComboBox {
                id: fieldHarness
                objectName: "launchHarness"
                Layout.fillWidth: true
                implicitHeight: 34
                model: root.controller ? root.controller.harnesses : []
                Accessible.name: "Harness"
            }
            TextField {
                id: fieldWorkspace
                objectName: "launchWorkspace"
                Layout.fillWidth: true
                placeholderText: "Workspace directory (absolute path)"
                color: root.ink
                placeholderTextColor: root.muted
                Accessible.name: "Workspace directory"
            }
            TextField {
                id: fieldCommand
                objectName: "launchCommand"
                visible: launcher.pty
                Layout.fillWidth: true
                placeholderText: "Command, for example bash -i"
                text: "bash -i"
                color: root.ink
                placeholderTextColor: root.muted
                font.family: "DejaVu Sans Mono"
                Accessible.name: "Command"
            }
            TextField {
                id: fieldModel
                objectName: "launchModel"
                visible: !launcher.pty
                Layout.fillWidth: true
                placeholderText: "Model, for example qwen3:8b"
                color: root.ink
                placeholderTextColor: root.muted
                Accessible.name: "Model"
            }
            TextArea {
                id: fieldPrompt
                objectName: "launchPrompt"
                visible: !launcher.pty
                Layout.fillWidth: true
                Layout.preferredHeight: 90
                placeholderText: "Task for the agent"
                wrapMode: TextEdit.Wrap
                color: root.ink
                placeholderTextColor: root.muted
                Accessible.name: "Task"
            }
            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 2 : 4
                Label {
                    text: "Priority"
                    color: root.muted
                }
                ComboBox {
                    id: fieldPriority
                    objectName: "launchPriority"
                    Layout.fillWidth: true
                    implicitHeight: 34
                    model: ["normal", "high", "background"]
                    Accessible.name: "CPU priority"
                }
                Label {
                    text: "Time limit (min)"
                    color: root.muted
                }
                TextField {
                    id: fieldMinutes
                    objectName: "launchMinutes"
                    Layout.fillWidth: true
                    text: "60"
                    inputMethodHints: Qt.ImhDigitsOnly
                    validator: IntValidator {
                        bottom: 1
                        top: 1440
                    }
                    color: root.ink
                    Accessible.name: "Time limit in minutes"
                }
                Label {
                    text: "Memory (MiB)"
                    color: root.muted
                }
                TextField {
                    id: fieldMemory
                    objectName: "launchMemory"
                    Layout.fillWidth: true
                    placeholderText: "default"
                    placeholderTextColor: root.muted
                    inputMethodHints: Qt.ImhDigitsOnly
                    color: root.ink
                    Accessible.name: "Memory limit in MiB"
                }
                Label {
                    text: "CPU (% of one)"
                    color: root.muted
                }
                TextField {
                    id: fieldCpu
                    objectName: "launchCpu"
                    Layout.fillWidth: true
                    placeholderText: "no cap"
                    placeholderTextColor: root.muted
                    inputMethodHints: Qt.ImhDigitsOnly
                    color: root.ink
                    Accessible.name: "CPU limit in percent of one CPU"
                }
            }
            Caption {
                objectName: "launchStatus"
                visible: launcher.submitted && !!root.controller && root.controller.status !== ""
                text: root.controller ? root.controller.status : ""
                color: root.caution
            }
            RowLayout {
                Button {
                    text: "Cancel"
                    onClicked: launcher.close()
                }
                Button {
                    objectName: "launchConfirm"
                    text: root.controller && root.controller.busy ? "Starting…" : "Start"
                    enabled: !!root.controller && !root.controller.busy && fieldName.text.trim() !== ""
                    onClicked: {
                        launcher.submitted = true;
                        root.controller.launch(fieldName.text, fieldHarness.currentText, fieldWorkspace.text, fieldCommand.text, fieldModel.text, fieldPrompt.text, {
                            priority: fieldPriority.currentText,
                            minutes: fieldMinutes.text,
                            memoryMiB: fieldMemory.text,
                            cpuPercent: fieldCpu.text
                        });
                    }
                }
            }
        }
        Connections {
            target: root.controller
            function onLaunched() {
                launcher.close();
                fieldName.clear();
                fieldPrompt.clear();
            }
        }
    }
    Dialog {
        id: stopConfirm
        objectName: "stopConfirm"
        parent: root.contentItem
        anchors.centerIn: parent
        modal: true
        width: Math.min(480, root.width - 24)
        property var record: null
        function ask(session) {
            record = session;
            open();
        }
        onClosed: record = null
        title: "Stop this session?"
        contentItem: ColumnLayout {
            Caption {
                text: stopConfirm.record ? stopConfirm.record.spec.name + "\n" + stopConfirm.record.id + "\nIts processes and child sessions are cancelled." : ""
                color: root.ink
            }
            RowLayout {
                Button {
                    text: "Cancel"
                    onClicked: stopConfirm.close()
                }
                Button {
                    objectName: "confirmStop"
                    text: "Stop session"
                    enabled: !!stopConfirm.record && !!root.controller && !root.controller.busy
                    onClicked: {
                        const id = stopConfirm.record.id;
                        stopConfirm.close();
                        root.controller.stop(id);
                    }
                }
            }
        }
    }
    Dialog {
        id: decision
        objectName: "decision"
        parent: root.contentItem
        anchors.centerIn: parent
        modal: true
        focus: true
        width: Math.min(520, review.width)
        property var record: null
        onClosed: record = null
        property string answer: ""
        property string scope: "once"
        function ask(item, choice, scopeChoice) {
            record = item;
            answer = choice;
            scope = choice === "approve" && scopeChoice ? scopeChoice : "once";
            open();
        }
        title: answer !== "approve" ? "Deny this request?" : scope === "once" ? "Approve this one action?" : "Approve for this " + scope + "?"
        contentItem: ColumnLayout {
            Caption {
                text: decision.record ? decision.record.action + "\n" + decision.record.session + "\n" + decision.record.risk + " risk" : ""
                color: root.ink
            }
            Caption {
                visible: !!decision.record && !!decision.record.args
                text: decision.record ? decision.record.args || "" : ""
                font.family: "DejaVu Sans Mono"
                font.pixelSize: 12
                color: root.ink
            }
            Caption {
                visible: decision.answer === "approve" && decision.scope !== "once"
                text: "Later requests of the same kind and target in this " + decision.scope + " are allowed without asking, until the grant expires or you revoke it. Guard never widens it beyond the session's capabilities."
                color: root.caution
            }
            RowLayout {
                Button {
                    text: "Cancel"
                    onClicked: decision.reject()
                }
                Button {
                    objectName: "confirmDecision"
                    text: decision.answer !== "approve" ? "Confirm denial" : decision.scope === "once" ? "Approve once" : "Approve for " + decision.scope
                    enabled: !!decision.record && (decision.answer === "deny" || decision.record.clear) && review.current(decision.record) && root.guard.items.some(i => i.key === decision.record.key)
                    onClicked: {
                        const key = decision.record.key;
                        const answer = decision.answer;
                        const scope = decision.scope;
                        decision.close();
                        if (scope === "once")
                            root.guard.submit(key, answer);
                        else
                            root.guard.submitScoped(key, answer, scope);
                    }
                }
            }
        }
    }
}
