import QtQuick
import Cerynth.Native

// The whole desktop: terrain, agents, windows, top bar, dock, launcher,
// Guard sheet, notifications, switcher, quick menu and lock screen.
// Shell.qml (compositor) and Preview.qml (window) both host this item.
FocusScope {
    id: desk
    focus: true

    // Services: real ones from Native, or synthetic ones in demo mode.
    readonly property Demo demo: Native.demo ? demoData : null
    property Demo demoData: Demo {}
    readonly property var backend: Native.demo ? demoData.backend : Native.monitor
    readonly property var guard: Native.demo ? demoData.guard : Native.guard
    readonly property var controller: Native.demo ? demoData.controller : Native.controller
    readonly property var system: Native.system
    readonly property var view: backend ? backend.data : ({})
    readonly property var sessions: view && view.sessions ? view.sessions : []
    readonly property var pending: guard && guard.items ? guard.items : []

    // Compositor hooks
    property Component surfaceComponent: null

    // Window management state
    property int workspace: 0
    readonly property int workspaces: 4
    property var frames: []
    property Item activeFrame: null
    property int stack: 1
    property string snapHint: ""
    readonly property rect workArea: Qt.rect(0, topBar.height, width, height - topBar.height - dock.reserved)

    // Overlays
    property bool locked: false
    property bool launcherOpen: false
    property bool sheetOpen: false
    property bool menuOpen: false
    property bool dnd: false
    readonly property bool overlay: launcherOpen || locked || switcher.visible

    readonly property var builtins: ({
            agents: {
                title: "Agents",
                glyph: "agents",
                component: agentsApp,
                size: Qt.size(1040, 660)
            },
            approvals: {
                title: "Approvals",
                glyph: "guard",
                component: approvalsApp,
                size: Qt.size(760, 640)
            },
            terminal: {
                title: "Agent terminal",
                glyph: "terminal",
                component: terminalApp,
                size: Qt.size(900, 560)
            },
            models: {
                title: "Models",
                glyph: "models",
                component: modelsApp,
                size: Qt.size(900, 600)
            },
            activity: {
                title: "Activity",
                glyph: "activity",
                component: activityApp,
                size: Qt.size(760, 620)
            },
            settings: {
                title: "Settings",
                glyph: "settings",
                component: settingsApp,
                size: Qt.size(820, 600)
            }
        })

    // ---- agents on the terrain -------------------------------------------
    function hashUnit(text, salt) {
        let h = 2166136261 ^ salt;
        for (let i = 0; i < text.length; ++i) {
            h ^= text.charCodeAt(i);
            h = Math.imul(h, 16777619);
        }
        return ((h >>> 0) % 10000) / 10000;
    }
    readonly property var spots: {
        const waiting = new Set(pending.map(p => p.session));
        return sessions.filter(s => !["completed", "failed", "cancelled"].includes(s.state)).slice(0, 8).map(s => ({
                    id: s.id,
                    name: s.spec ? s.spec.name : "Agent",
                    state: s.state,
                    x: 0.14 + hashUnit(s.id, 1) * 0.58,
                    y: 0.22 + hashUnit(s.id, 7) * 0.5,
                    height: s.load !== undefined ? 0.25 + s.load * 0.6 : (s.state === "running" ? 0.6 : 0.4),
                    pending: waiting.has(s.id) || s.state === "waiting_for_approval"
                }));
    }

    // ---- window management ------------------------------------------------
    function openApp(key, props) {
        const spec = builtins[key];
        if (!spec)
            return null;
        const existing = frames.find(f => f.appKey === key);
        if (existing) {
            if (props && existing.surfaceItem === null && existing.children)
                existing.contentProps = props;
            show(existing);
            return existing;
        }
        const w = Math.min(spec.size.width, workArea.width - 80), h = Math.min(spec.size.height, workArea.height - 60);
        const n = frames.length % 6;
        const f = frameComponent.createObject(windowLayer, {
            desk: desk,
            kind: "app",
            appKey: key,
            content: spec.component,
            contentProps: props || {},
            title: spec.title,
            glyph: spec.glyph,
            workspace: workspace,
            x: Math.round(workArea.x + (workArea.width - w) / 2 + (n - 2) * 28),
            y: Math.round(workArea.y + Math.max(16, (workArea.height - h) / 2 - 20 + (n - 2) * 22)),
            width: w,
            height: h
        });
        frames = frames.concat([f]);
        focusFrame(f);
        return f;
    }
    function addSurface(shellSurface, toplevel) {
        const n = frames.length % 6;
        const f = frameComponent.createObject(windowLayer, {
            desk: desk,
            kind: "surface",
            shellSurface: shellSurface,
            toplevel: toplevel,
            workspace: workspace,
            x: Math.round(workArea.x + 120 + n * 36),
            y: Math.round(workArea.y + 50 + n * 30)
        });
        frames = frames.concat([f]);
        focusFrame(f);
        return f;
    }
    function removeFrame(f) {
        frames = frames.filter(x => x !== f);
        if (activeFrame === f)
            activeFrame = null;
        focusTop();
        f.destroy();
    }
    function focusFrame(f) {
        if (!f)
            return;
        f.z = ++stack;
        activeFrame = f;
        f.focusContent();
    }
    function focusTop() {
        const visible = frames.filter(f => f.visible).sort((a, b) => b.z - a.z);
        if (visible.length)
            focusFrame(visible[0]);
        else
            desk.forceActiveFocus();
    }
    function show(f) {
        if (f.workspace !== workspace)
            workspace = f.workspace;
        f.minimized = false;
        focusFrame(f);
    }
    function minimize(f) {
        f.minimized = true;
        if (activeFrame === f)
            activeFrame = null;
        focusTop();
    }
    function toggleFrame(f) {
        if (activeFrame === f && f.visible)
            minimize(f);
        else
            show(f);
    }
    function moveToWorkspace(f, ws) {
        if (!f || ws < 0 || ws >= workspaces)
            return;
        f.workspace = ws;
        workspace = ws;
        focusFrame(f);
    }
    onWorkspaceChanged: focusTop()

    // ---- actions ------------------------------------------------------------
    function launchDesktopApp(app) {
        if (app && app.exec)
            Native.launcher.launch(app.exec);
    }
    function startAgentTask(task) {
        openApp("agents", {
            draftTask: task
        });
    }
    function lock() {
        launcherOpen = false;
        sheetOpen = false;
        menuOpen = false;
        locked = true;
    }
    function notify(title, body, tone, action) {
        if (!dnd || tone === "attention")
            toasts.push(title, body, tone, action);
    }
    function sessionName(id) {
        const s = sessions.find(x => x.id === id);
        return s && s.spec ? s.spec.name : "An agent";
    }

    Connections {
        target: Native.keys
        function onShortcut(combo) {
            if (desk.locked)
                return;
            switch (combo) {
            case "Meta":
            case "Meta+Space":
                desk.launcherOpen = !desk.launcherOpen;
                break;
            case "Meta+L":
                desk.lock();
                break;
            case "Meta+A":
                desk.sheetOpen = !desk.sheetOpen;
                break;
            case "Meta+N":
                desk.openApp("agents", {
                    draftTask: " "
                });
                break;
            case "Meta+T":
                desk.openApp("terminal");
                break;
            case "Meta+Return":
                {
                    const term = Native.apps.first(["org.kde.konsole", "foot", "com.system76.CosmicTerm", "Alacritty", "kitty", "org.gnome.Console"]);
                    desk.launchDesktopApp(term);
                    break;
                }
            case "Meta+Q":
                if (desk.activeFrame)
                    desk.activeFrame.close();
                break;
            case "Meta+Up":
                if (desk.activeFrame)
                    desk.activeFrame.toggleMaximize();
                break;
            case "Meta+Down":
                if (desk.activeFrame)
                    desk.minimize(desk.activeFrame);
                break;
            case "Meta+Left":
            case "Meta+Right":
                if (desk.activeFrame)
                    desk.activeFrame.snap(combo === "Meta+Left" ? "left" : "right");
                break;
            case "Meta+Shift+Left":
            case "Meta+Shift+Right":
                desk.moveToWorkspace(desk.activeFrame, desk.workspace + (combo.endsWith("Left") ? -1 : 1));
                break;
            case "Alt+Tab":
            case "Alt+Shift+Tab":
                switcher.step(combo === "Alt+Tab" ? 1 : -1);
                break;
            default:
                if (/^Meta\+[1-4]$/.test(combo))
                    desk.workspace = parseInt(combo.slice(-1)) - 1;
            }
        }
        function onAltReleased() {
            switcher.commit();
        }
    }
    // New approval requests raise a notification once each.
    property var announced: ({})
    onPendingChanged: {
        const seen = Object.assign({}, announced);
        for (const item of pending) {
            if (seen[item.id])
                continue;
            seen[item.id] = true;
            if (Object.keys(announced).length || !Native.demo)
                notify(sessionName(item.session) + " needs your approval", item.action, "attention", () => desk.sheetOpen = true);
        }
        announced = seen;
    }
    property var lastStates: ({})
    onSessionsChanged: {
        const now = {};
        for (const s of sessions) {
            now[s.id] = s.state;
            if (s.state === "failed" && lastStates[s.id] && lastStates[s.id] !== "failed")
                notify(s.spec.name + " failed", "Open Agents to see what happened.", "danger", () => desk.openApp("agents", {
                        selected: s.id
                    }));
        }
        lastStates = now;
    }
    Connections {
        target: desk.controller
        ignoreUnknownSignals: true
        function onLaunched(session) {
            desk.notify("Agent started", desk.sessionName(session), "info", () => desk.openApp("agents", {
                    selected: session
                }));
        }
    }
    Connections {
        target: Native.launcher
        function onFailed(message) {
            desk.notify(message, "The app may not be installed for Wayland.", "danger", null);
        }
    }

    // Demo tour for screenshots: "agents", "launcher:query", "sheet", "lock", "menu", "max:agents", ...
    Timer {
        running: Native.tour.length > 0
        interval: 250
        onTriggered: {
            for (const step of Native.tour) {
                const [what, arg] = step.split(":");
                if (desk.builtins[what])
                    desk.openApp(what, what === "agents" && arg ? {
                        draftTask: arg
                    } : undefined);
                else if (what === "launcher")
                    desk.launcherOpen = true;
                else if (what === "sheet")
                    desk.sheetOpen = true;
                else if (what === "menu")
                    desk.menuOpen = true;
                else if (what === "lock")
                    desk.lock();
                else if (what === "max" && desk.activeFrame)
                    desk.activeFrame.toggleMaximize();
                else if (what === "snap" && desk.activeFrame)
                    desk.activeFrame.snap(arg || "left");
                else if (what === "toast")
                    desk.notify("Docs writer needs your approval", "git.push  origin/main", "attention", () => {});
            }
        }
    }

    // ---- layers -------------------------------------------------------------
    // Everything under the panels; the launcher and lock screen blur it.
    readonly property Item scene: sceneItem
    Item {
        id: sceneItem
        anchors.fill: parent
        Terrain {
            id: terrain
            anchors.fill: parent
            spots: desk.spots
            glow: desk.locked ? 0.55 : 1
        }
        AgentMarkers {
            anchors.fill: parent
            spots: desk.spots
            visible: !desk.locked
            onChosen: id => desk.openApp("agents", {
                    selected: id
                })
        }
        // Desktop background clicks clear focus and close popovers.
        TapHandler {
            onTapped: {
                desk.menuOpen = false;
                desk.activeFrame = null;
                desk.forceActiveFocus();
            }
        }
        Item {
            id: windowLayer
            anchors.fill: parent
            // Nothing of the person's work shows behind the lock screen.
            visible: !desk.locked
        }
        // Where a dragged window will snap.
        Rectangle {
            visible: desk.snapHint !== ""
            x: desk.snapHint === "right" ? desk.width / 2 + 8 : 8
            y: desk.workArea.y + 8
            width: desk.snapHint === "top" ? desk.width - 16 : desk.width / 2 - 16
            height: desk.workArea.height - 16
            radius: Theme.radiusWindow
            color: Qt.rgba(0.44, 0.72, 0.63, 0.12)
            border.color: Theme.jade
            border.width: 1
        }
    }
    TopBar {
        id: topBar
        desk: desk
    }
    Dock {
        id: dock
        desk: desk
    }
    Toasts {
        id: toasts
        desk: desk
    }
    GuardSheet {
        desk: desk
    }
    QuickMenu {
        desk: desk
    }
    Launcher {
        desk: desk
    }
    Switcher {
        id: switcher
        desk: desk
    }
    LockScreen {
        desk: desk
    }

    Component {
        id: frameComponent
        Frame {}
    }
    Component {
        id: agentsApp
        AgentsApp {}
    }
    Component {
        id: approvalsApp
        ApprovalsApp {}
    }
    Component {
        id: terminalApp
        TerminalApp {}
    }
    Component {
        id: modelsApp
        ModelsApp {}
    }
    Component {
        id: activityApp
        ActivityApp {}
    }
    Component {
        id: settingsApp
        SettingsApp {}
    }
}
