pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

ApplicationWindow {
    id: root
    required property var backend
    property var guard: null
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
        if (!decision.visible && index >= 0 && index < tabs.count)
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
        sequence: "Ctrl+R"
        enabled: !root.backend.refreshing
        onActivated: root.backend.refresh()
    }
    width: 1120
    height: 760
    visible: true
    title: "Cerynth Observer"
    readonly property bool compact: width < 880
    readonly property color ink: "#f0f6fb"
    readonly property color muted: "#adc2d6"
    readonly property color accent: "#74e3cb"
    readonly property color surface: "#172432"
    readonly property color caution: "#ffc879"
    readonly property string connection: prototypeMode ? "Demo" : view.stale ? (view.agentError ? "Offline" : "Connecting") : "Live"
    readonly property var pages: ["Sessions", "Timeline", "GPU", "Approvals", "Agents", "Compare"]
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
                text: root.compact ? "Observer" : "Cerynth Observer"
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
                            RowLayout {
                                Button {
                                    objectName: "deny"
                                    text: "Deny"
                                    enabled: review.current(requestRow.modelData)
                                    onClicked: decision.ask(requestRow.modelData, "deny")
                                }
                                Button {
                                    objectName: "approve"
                                    text: "Approve once"
                                    enabled: review.current(requestRow.modelData) && requestRow.modelData.clear
                                    onClicked: decision.ask(requestRow.modelData, "approve")
                                }
                            }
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
        }
        Caption {
            text: root.guard ? "Guard enabled for one-time decisions. Session controls are read-only." : "Read-only session monitor"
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
        function ask(item, choice) {
            record = item;
            answer = choice;
            open();
        }
        title: answer === "approve" ? "Approve this one action?" : "Deny this request?"
        contentItem: ColumnLayout {
            Caption {
                text: decision.record ? decision.record.action + "\n" + decision.record.session + "\n" + decision.record.risk + " risk" : ""
                color: root.ink
            }
            RowLayout {
                Button {
                    text: "Cancel"
                    onClicked: decision.reject()
                }
                Button {
                    objectName: "confirmDecision"
                    text: decision.answer === "approve" ? "Approve once" : "Confirm denial"
                    enabled: !!decision.record && (decision.answer === "deny" || decision.record.clear) && review.current(decision.record) && root.guard.items.some(i => i.key === decision.record.key)
                    onClicked: {
                        const key = decision.record.key;
                        decision.close();
                        root.guard.submit(key, decision.answer);
                    }
                }
            }
        }
    }
}
