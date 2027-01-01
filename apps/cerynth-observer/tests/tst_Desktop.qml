import QtQuick
import QtTest
import ".." as Ui

TestCase {
    name: "Desktop"
    when: windowShown
    QtObject {
        id: mock
        property var data: ({
                sessions: [],
                events: [],
                stale: false
            })
        property bool refreshing: false
        property string selectedSession: ""
        property string peerSession: ""
        property int requests: 0
        function refresh() {
            requests++;
        }
    }
    Ui.Main {
        id: desktop
        backend: mock
    }
    function cleanup() {
        desktop.confirmation.close();
        desktop.guard = null;
        desktop.controller = null;
        tryVerify(() => !desktop.confirmation.visible);
    }
    function init() {
        mock.data = {
            sessions: [],
            events: [],
            stale: false
        };
        mock.selectedSession = "";
        mock.peerSession = "";
        approvals.items = [];
        approvals.submitted = "";
        findChild(desktop.contentItem, "sessionSearch").clear();
        desktop.width = 1080;
        desktop.height = 720;
        desktop.navigate(0);
        desktop.requestActivate();
        tryVerify(() => desktop.active);
    }
    function test_responsiveStatus() {
        desktop.width = 420;
        tryVerify(() => desktop.compact);
        const selector = findChild(desktop.contentItem, "pageSelector");
        tryVerify(() => selector.visible);
        selector.activated(1);
        compare(desktop.page, 1);
        mock.data = {
            stale: true
        };
        compare(desktop.connection, "Connecting");
        mock.data = {
            stale: true,
            agentError: "<b>unsafe</b>"
        };
        compare(desktop.connection, "Offline");
        desktop.width = 960;
        tryVerify(() => !selector.visible);
        compare(desktop.page, 1);
    }
    function test_contrast() {
        function luminance(c) {
            function linear(x) {
                return x <= 0.04045 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4);
            }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b);
        }
        for (const c of [desktop.ink, desktop.muted, desktop.accent, desktop.caution])
            verify((luminance(c) + 0.05) / (luminance(desktop.surface) + 0.05) >= 4.5);
    }
    function test_filter() {
        mock.data = {
            sessions: [
                {
                    id: "one",
                    state: "running",
                    spec: {
                        name: "Example <b>one</b>",
                        harness: "pty"
                    },
                    boundary: "process"
                }
            ]
        };
        const search = findChild(desktop.contentItem, "sessionSearch");
        const list = findChild(desktop.contentItem, "sessionList");
        search.text = "Other";
        tryCompare(list, "count", 0);
        search.text = "RUNNING";
        tryCompare(list, "count", 1);
        list.forceActiveFocus();
        keyClick(Qt.Key_Return);
        tryCompare(mock, "selectedSession", "one");
        search.clear();
    }
    function test_details() {
        const snapshot = {
            id: "alpha",
            spec: {
                name: "<b>alpha</b>",
                harness: "pty"
            },
            state: "running",
            boundary: "process"
        };
        mock.data = {
            sessions: [snapshot],
            stale: false
        };
        mock.selectedSession = "alpha";
        compare(desktop.selected.state, "running");
        mock.data = {
            sessions: [Object.assign({}, snapshot, {
                    state: "paused"
                })],
            stale: false
        };
        compare(desktop.selected.state, "paused");
        mock.selectedSession = "missing";
        verify(!desktop.selected);
        mock.data = {
            sessions: [],
            stale: true
        };
        verify(!desktop.selected);
    }
    Component {
        id: prototype
        Ui.Prototype {}
    }
    function test_prototypeClick() {
        const demo = createTemporaryObject(prototype, null);
        verify(demo !== null);
        tryVerify(() => demo.visible);
        const list = findChild(demo.contentItem, "sessionList");
        tryVerify(() => list.itemAtIndex(1) !== null);
        mouseClick(list.itemAtIndex(1));
        tryVerify(() => demo.selected !== null);
        compare(demo.selected.state, "completed");
        mouseClick(list.itemAtIndex(0));
        compare(demo.selected.state, "running");
        demo.backend.refresh();
        compare(demo.selected.state, "paused");
        compare(demo.connection, "Demo");
        demo.close();
    }
    function test_timeline() {
        const row = {
            category: "tool",
            name: "example",
            attributes: {
                source: "runtime"
            },
            sequence: 1,
            timestamp_ms: 0
        };
        mock.data = {
            stale: false,
            events: [Object.assign({}, row, {
                    session_id: "first"
                }), Object.assign({}, row, {
                    session_id: "second"
                })]
        };
        desktop.navigate(1);
        const timeline = findChild(desktop.contentItem, "timeline");
        tryCompare(timeline, "count", 2);
        mock.selectedSession = "second";
        tryCompare(timeline, "count", 1);
        compare(timeline.model[0].session_id, "second");
        mock.selectedSession = "removed";
        tryCompare(timeline, "count", 0);
        mock.selectedSession = "";
        tryCompare(timeline, "count", 2);
        compare(desktop.whenRecorded(-1), "Unavailable");
    }
    function test_metrics() {
        compare(desktop.bytes(0), "0.0 MiB");
        compare(desktop.bytes(1048576), "1.0 MiB");
        compare(desktop.cpuTime(2500000), "2.500 s cumulative");
        compare(desktop.flag(false, "yes", "no"), "no");
        for (const value of [null, undefined, -1, NaN, Infinity, "1"]) {
            compare(desktop.quantity(value), "Unavailable");
            compare(desktop.cpuTime(value), "Unavailable");
        }
        for (let i = 0; i < 1000; i++)
            mock.data = {
                accounting: {
                    tasks_current: i
                },
                stale: false
            };
        compare(desktop.view.accounting.tasks_current, 999);
    }
    QtObject {
        id: approvals
        readonly property bool busy: false
        readonly property string status: "Fixture"
        property var items: []
        property var grants: []
        property var paused: ({})
        property string submitted: ""
        property var commands: []
        function refresh() {
        }
        function submit(key, choice) {
            submitted = key + choice;
        }
        function submitScoped(key, choice, scope) {
            submitted = key + choice + ":" + scope;
        }
        function revokeGrant(id) {
            commands = commands.concat(["revoke " + id]);
        }
        function pause(id) {
            commands = commands.concat(["pause " + id]);
        }
        function resume(id) {
            commands = commands.concat(["resume " + id]);
        }
    }
    QtObject {
        id: control
        property bool busy: false
        property string status: ""
        property string terminal: ""
        property string terminalStatus: ""
        property string terminalSession: ""
        readonly property string defaultWorkspace: "/work"
        readonly property var harnesses: ["generic_pty", "opencode"]
        property var calls: []
        signal launched(string session)
        function launch(name, harness, workspace, command, model, prompt, budget) {
            calls = calls.concat([["launch", name, harness, workspace, command, model, prompt, budget.priority, budget.minutes, budget.memoryMiB, budget.cpuPercent].join("|")]);
        }
        function stop(id) {
            calls = calls.concat(["stop " + id]);
        }
        function cleanup(id) {
            calls = calls.concat(["cleanup " + id]);
        }
        function attach(id) {
            terminalSession = id;
            terminal = "attached to " + id;
            terminalStatus = "Attached";
        }
        function detach() {
            terminalSession = "";
            terminal = "";
        }
        function send(line) {
            calls = calls.concat(["send " + line]);
        }
        function interrupt() {
            calls = calls.concat(["interrupt"]);
        }
    }
    readonly property var liveSession: ({
            id: "first",
            spec: {
                name: "review",
                harness: "generic_pty"
            },
            state: "running",
            boundary: "bubblewrap_systemd"
        })
    function withControls() {
        control.calls = [];
        control.status = "";
        approvals.commands = [];
        approvals.paused = {};
        approvals.grants = [];
        desktop.controller = control;
        desktop.guard = approvals;
        mock.data = {
            sessions: [liveSession],
            events: [],
            stale: false
        };
        mock.selectedSession = "first";
        tryVerify(() => !!desktop.selected);
    }
    function test_controlsHiddenWhenReadOnly() {
        desktop.controller = null;
        verify(!findChild(desktop.contentItem, "newAgent").visible);
        mock.data = {
            sessions: [liveSession],
            events: [],
            stale: false
        };
        mock.selectedSession = "first";
        tryVerify(() => !!desktop.selected);
        verify(!findChild(desktop.contentItem, "sessionActions").visible);
        desktop.navigate(6);
        verify(findChild(desktop.contentItem, "terminalState").text.includes("--control"));
    }
    function test_launchDialog() {
        withControls();
        const button = findChild(desktop.contentItem, "newAgent");
        verify(button.visible && button.enabled);
        button.clicked();
        const dialog = findChild(desktop.contentItem, "launcher");
        tryVerify(() => dialog.opened);
        const confirm = findChild(dialog.contentItem, "launchConfirm");
        verify(!confirm.enabled);
        findChild(dialog.contentItem, "launchName").text = "Repo review";
        compare(findChild(dialog.contentItem, "launchWorkspace").text, "/work");
        verify(findChild(dialog.contentItem, "launchCommand").visible);
        verify(!findChild(dialog.contentItem, "launchModel").visible);
        verify(confirm.enabled);
        findChild(dialog.contentItem, "launchMemory").text = "512";
        confirm.clicked();
        compare(control.calls, ["launch|Repo review|generic_pty|/work|bash -i|||normal|60|512|"]);
        // Navigation is held while a dialog is open.
        desktop.navigate(2);
        compare(desktop.page, 0);
        control.launched("first");
        tryVerify(() => !dialog.visible);
        keyClick(Qt.Key_N, Qt.ControlModifier);
        tryVerify(() => dialog.opened);
        findChild(dialog.contentItem, "launchHarness").currentIndex = 1;
        verify(!findChild(dialog.contentItem, "launchCommand").visible);
        verify(findChild(dialog.contentItem, "launchModel").visible);
        dialog.close();
        tryVerify(() => !dialog.visible);
    }
    function test_stopNeedsConfirmation() {
        withControls();
        const stop = findChild(desktop.contentItem, "stopSession");
        verify(stop.visible && stop.enabled);
        stop.clicked();
        const dialog = findChild(desktop.contentItem, "stopConfirm");
        tryVerify(() => dialog.opened);
        compare(control.calls, []);
        findChild(dialog.contentItem, "confirmStop").clicked();
        tryVerify(() => !dialog.visible);
        compare(control.calls, ["stop first"]);
        mock.data = {
            sessions: [Object.assign({}, liveSession, {
                    state: "completed"
                })],
            events: [],
            stale: false
        };
        tryVerify(() => !findChild(desktop.contentItem, "stopSession").visible);
        const clean = findChild(desktop.contentItem, "cleanupSession");
        verify(clean.visible);
        clean.clicked();
        compare(control.calls, ["stop first", "cleanup first"]);
        keyClick(Qt.Key_X, Qt.ControlModifier | Qt.ShiftModifier);
        verify(!dialog.visible);
    }
    function test_pauseAndResume() {
        withControls();
        const pause = findChild(desktop.contentItem, "pauseSession");
        compare(pause.text, "Pause");
        pause.clicked();
        compare(approvals.commands, ["pause first"]);
        approvals.paused = {
            first: "Paused"
        };
        tryCompare(pause, "text", "Resume");
        verify(findChild(desktop.contentItem, "pausedState").visible);
        keyClick(Qt.Key_P, Qt.ControlModifier | Qt.ShiftModifier);
        compare(approvals.commands, ["pause first", "resume first"]);
        verify(findChild(desktop.contentItem, "homeSummary").text.includes("1 paused"));
    }
    function test_terminalAttachesOnlyWhileShown() {
        withControls();
        compare(control.terminalSession, "");
        keyClick(Qt.Key_T, Qt.ControlModifier);
        tryCompare(desktop, "page", 6);
        tryCompare(control, "terminalSession", "first");
        compare(findChild(desktop.contentItem, "terminalOutput").text, "attached to first");
        const input = findChild(desktop.contentItem, "terminalInput");
        input.text = "ls -la";
        input.accepted();
        compare(input.text, "");
        findChild(desktop.contentItem, "interrupt").clicked();
        compare(control.calls, ["send ls -la", "interrupt"]);
        desktop.navigate(0);
        tryCompare(control, "terminalSession", "");
    }
    function test_scopedApprovalAndGrants() {
        withControls();
        approvals.items = [
            {
                key: "k",
                id: "request",
                session: "first",
                action: "git.push  ·  origin/main",
                args: "{\n    \"refspec\": \"main\"\n}",
                task: "task-1",
                scopable: true,
                risk: "medium",
                expires: Date.now() / 1000 + 80,
                clear: true
            }
        ];
        approvals.grants = [
            {
                id: "grant-1",
                session: "first",
                kind: "fs.read",
                target: "docs/*",
                scope: "session",
                uses: 3,
                expires: Date.now() / 1000 + 600
            }
        ];
        desktop.navigate(3);
        const list = findChild(desktop.contentItem, "pending");
        tryVerify(() => list.itemAtIndex(0) !== null);
        const row = list.itemAtIndex(0);
        verify(findChild(row, "requestArgs").text.includes("refspec"));
        const scope = findChild(row, "scope");
        verify(scope.visible);
        compare(scope.count, 3);
        scope.currentIndex = 2;
        const approve = findChild(row, "approve");
        compare(approve.text, "Approve…");
        approve.clicked();
        const dialog = desktop.confirmation;
        tryVerify(() => dialog.visible);
        const confirm = findChild(dialog.contentItem, "confirmDecision");
        compare(confirm.text, "Approve for session");
        confirm.clicked();
        tryVerify(() => !dialog.visible);
        compare(approvals.submitted, "kapprove:session");
        const grants = findChild(desktop.contentItem, "grants");
        tryVerify(() => grants.itemAtIndex(0) !== null);
        findChild(grants.itemAtIndex(0), "revokeGrant").clicked();
        compare(approvals.commands, ["revoke grant-1"]);
        approvals.items = [Object.assign({}, approvals.items[0], {
                task: "",
                scopable: false
            })];
        tryVerify(() => list.itemAtIndex(0) !== null && !findChild(list.itemAtIndex(0), "scope").visible);
        approvals.items = [];
    }
    function test_modelsPage() {
        mock.data = {
            sessions: [],
            events: [],
            stale: false,
            modelsError: "cannot reach Ollama endpoint"
        };
        desktop.navigate(2);
        verify(findChild(desktop.contentItem, "models").text.includes("cannot reach Ollama"));
        mock.data = {
            sessions: [],
            events: [],
            stale: false,
            models: [
                {
                    name: "qwen3:8b",
                    size: 5242880000
                }
            ],
            adapters: [
                {
                    name: "codex",
                    installed: true,
                    version: "1.2.3",
                    authentication: "logged_in"
                },
                {
                    name: "hermes",
                    installed: false,
                    version: "not_installed",
                    authentication: "not_installed"
                }
            ]
        };
        verify(findChild(desktop.contentItem, "models").text.includes("qwen3:8b  ·  5000.0 MiB"));
        const harnesses = findChild(desktop.contentItem, "harnesses").text;
        verify(harnesses.includes("codex  ·  installed 1.2.3  ·  logged_in"));
        verify(harnesses.includes("hermes  ·  not installed"));
    }
    function test_decision() {
        desktop.guard = approvals;
        mock.data = {
            sessions: [
                {
                    id: "first",
                    spec: {
                        name: "review",
                        harness: "example"
                    },
                    state: "running",
                    boundary: "process"
                }
            ],
            stale: false
        };
        const item = {
            key: "one",
            id: "request",
            session: "first",
            action: "Read fixture",
            risk: "low",
            expires: Date.now() / 1000 + 80,
            clear: true
        };
        approvals.items = [item];
        desktop.navigate(3);
        const list = findChild(desktop.contentItem, "pending");
        tryVerify(() => list.itemAtIndex(0) !== null);
        const button = findChild(list.itemAtIndex(0), "approve");
        verify(button.enabled);
        button.clicked();
        const dialog = desktop.confirmation;
        tryVerify(() => dialog.visible);
        compare(approvals.submitted, "");
        const confirm = findChild(dialog.contentItem, "confirmDecision");
        verify(confirm.enabled);
        approvals.items = [Object.assign({}, item, {
                key: "changed"
            })];
        verify(!confirm.enabled);
        dialog.reject();
        tryVerify(() => !dialog.visible);
        dialog.ask(approvals.items[0], "deny");
        verify(confirm.enabled);
        confirm.clicked();
        tryVerify(() => !dialog.visible);
        compare(approvals.submitted, "changeddeny");
        approvals.items = [Object.assign({}, item, {
                expires: 1
            })];
        tryVerify(() => list.itemAtIndex(0) !== null && !findChild(list.itemAtIndex(0), "approve").enabled);
        desktop.guard = null;
    }
    function test_agents() {
        mock.data = {
            stale: false,
            agents: [
                {
                    id: "one",
                    name: "Agent",
                    state: "running",
                    depth: 0,
                    cycle: false,
                    missing: false
                }
            ]
        };
        desktop.navigate(4);
        const list = findChild(desktop.contentItem, "agents");
        tryVerify(() => list.itemAtIndex(0) !== null);
        mouseClick(list.itemAtIndex(0));
        tryCompare(mock, "selectedSession", "one");
        compare(desktop.page, 0);
    }
    function test_comparison() {
        compare(desktop.ratio(0, 100), "0.0% of kernel maximum");
        compare(desktop.ratio(15, 20), "75.0% of kernel maximum");
        compare(desktop.ratio(1, 0), "Ratio unavailable");
        compare(desktop.ratio(undefined, 10), "Ratio unavailable");
        compare(desktop.delta(2097152, 1048576), "RAM A − B   +1.0 MiB");
        compare(desktop.delta(0, 1048576), "RAM A − B   −1.0 MiB");
        compare(desktop.delta(0, null), "RAM difference unavailable");
        desktop.width = 420;
        desktop.navigate(5);
        compare(desktop.page, 5);
        verify(!desktop.peer);
    }
    function test_demoObservability() {
        const demo = createTemporaryObject(prototype, null);
        verify(demo !== null);
        tryVerify(() => demo.visible);
        const timeline = findChild(demo.contentItem, "timeline");
        demo.navigate(1);
        tryCompare(timeline, "count", 2);
        tryVerify(() => timeline.itemAtIndex(0) !== null);
        mouseClick(timeline.itemAtIndex(0));
        tryCompare(demo, "page", 0);
        compare(demo.selected.spec.name, "Workspace review");
        compare(timeline.count, 1);
        demo.navigate(5);
        demo.backend.peerSession = demo.view.sessions[1].id;
        compare(demo.peer.spec.name, "Documentation check");
        compare(demo.delta(demo.view.accounting.memory_current_bytes, demo.view.peerAccounting.memory_current_bytes), "RAM A − B   +64.0 MiB");
        demo.backend.selectedSession = demo.backend.peerSession;
        verify(!demo.view.peerAccounting);
        demo.close();
    }
    function test_minimumLayout() {
        const demo = createTemporaryObject(prototype, null, {
            width: 400,
            height: 500
        });
        verify(demo !== null);
        const list = findChild(demo.contentItem, "sessionList");
        const details = findChild(demo.contentItem, "sessionDetails");
        const search = findChild(demo.contentItem, "sessionSearch");
        tryVerify(() => list.itemAtIndex(0) !== null && list.height >= list.itemAtIndex(0).height);
        verify(search.placeholderTextColor == demo.muted);
        mouseClick(list.itemAtIndex(0));
        tryVerify(() => !!demo.selected);
        verify(details.height >= 80);
        verify(details.mapToItem(demo.contentItem, 0, 0).y >= list.mapToItem(demo.contentItem, 0, list.height).y);
        list.positionViewAtIndex(1, ListView.Contain);
        tryVerify(() => list.itemAtIndex(1) !== null);
        mouseClick(list.itemAtIndex(1));
        tryCompare(demo.backend, "selectedSession", demo.view.sessions[1].id);
        for (let page = 0; page < 7; ++page) {
            demo.navigate(page);
            compare(demo.page, page);
            compare(findChild(demo.contentItem, "pageSelector").currentIndex, page);
        }
        demo.close();
    }
    function test_keyboardEventReturn() {
        const demo = createTemporaryObject(prototype, null);
        demo.requestActivate();
        tryVerify(() => demo.active);
        const search = findChild(demo.contentItem, "sessionSearch");
        search.text = "no match";
        keyClick(Qt.Key_2, Qt.ControlModifier);
        tryCompare(demo, "page", 1);
        const timeline = findChild(demo.contentItem, "timeline");
        timeline.forceActiveFocus();
        timeline.currentIndex = 1;
        keyClick(Qt.Key_Return);
        tryCompare(demo, "page", 0);
        compare(demo.backend.selectedSession, demo.view.sessions[1].id);
        compare(search.text, "");
        compare(findChild(demo.contentItem, "sessionList").currentIndex, 1);
        demo.close();
    }
    function test_comparePickers() {
        const demo = createTemporaryObject(prototype, null);
        demo.requestActivate();
        tryVerify(() => demo.active);
        demo.navigate(5);
        const left = findChild(demo.contentItem, "sessionA");
        const right = findChild(demo.contentItem, "sessionB");
        tryVerify(() => left.visible && !right.enabled);
        left.forceActiveFocus();
        keyClick(Qt.Key_Down);
        tryVerify(() => !!demo.selected);
        compare(demo.selected.id, demo.view.sessions[0].id);
        tryVerify(() => right.enabled);
        right.forceActiveFocus();
        keyClick(Qt.Key_Down);
        tryVerify(() => !!demo.peer);
        compare(demo.peer.id, demo.view.sessions[1].id);
        compare(findChild(demo.contentItem, "ramDifference").text, "RAM A − B   +64.0 MiB");
        left.forceActiveFocus();
        keyClick(Qt.Key_Down);
        tryCompare(demo.backend, "peerSession", "");
        compare(right.currentIndex, -1);
        demo.close();
    }
    function test_gpuStates() {
        desktop.navigate(2);
        const gpu = findChild(desktop.contentItem, "gpu");
        const state = findChild(desktop.contentItem, "gpuState");
        tryVerify(() => state.visible);
        compare(state.text, "No devices or jobs reported");
        mock.data = {
            stale: false,
            gpuUnavailable: true
        };
        compare(state.text, "GPU data unavailable");
        mock.data = {
            stale: false,
            devices: [
                {
                    name: "Example GPU",
                    used_bytes: 0,
                    total_bytes: 100,
                    utilization_percent: 0
                }
            ],
            jobs: [
                {
                    state: "queued",
                    request: {
                        session_id: "example",
                        memory_bytes: 10,
                        priority: 0
                    }
                }
            ]
        };
        tryCompare(gpu, "count", 2);
        tryVerify(() => gpu.itemAtIndex(1) !== null);
        verify(gpu.itemAtIndex(1).text.includes("Priority 0"));
        verify(!state.visible);
    }
    function test_cancelWhenStale() {
        desktop.guard = approvals;
        mock.data = {
            stale: false,
            sessions: [
                {
                    id: "visible",
                    spec: {
                        name: "Sample",
                        harness: "pty"
                    },
                    state: "running",
                    boundary: "process"
                }
            ]
        };
        const row = {
            key: "pending",
            id: "id",
            action: "Read sample",
            risk: "low",
            session: "visible",
            expires: Date.now() / 1000 + 60,
            clear: true
        };
        approvals.items = [row];
        desktop.navigate(3);
        desktop.confirmation.ask(row, "approve");
        tryVerify(() => desktop.confirmation.visible);
        desktop.navigate(1);
        compare(desktop.page, 3);
        mock.data = {
            stale: true,
            agentError: "disconnected",
            sessions: []
        };
        tryVerify(() => !desktop.confirmation.visible);
        compare(approvals.submitted, "");
        compare(findChild(desktop.contentItem, "pending").count, 0);
    }
    function test_navigation() {
        compare(desktop.page, 0);
        keyClick(Qt.Key_2, Qt.ControlModifier);
        tryCompare(desktop, "page", 1);
        desktop.navigate(2);
        desktop.navigate(-1);
        desktop.navigate(99);
        compare(desktop.page, 2);
        keyClick(Qt.Key_1, Qt.ControlModifier);
        tryCompare(desktop, "page", 0);
        let previous = mock.requests;
        keyClick(Qt.Key_R, Qt.ControlModifier);
        tryCompare(mock, "requests", previous + 1);
    }
}
