pragma Singleton
import QtQuick

// Design tokens. Night terrain of the Ceryneian highlands: lichen and moss
// grounds, jade contours, antler gold for anything that needs the person,
// heather for agent identity, rose for refusal.
QtObject {
    // Grounds
    readonly property color night: "#17262B"
    readonly property color moss: "#24393B"
    readonly property color mossHigh: "#2E4749"
    readonly property color glass: Qt.rgba(0.09, 0.15, 0.17, 0.72)
    readonly property color glassStrong: Qt.rgba(0.08, 0.13, 0.15, 0.88)
    readonly property color hairline: Qt.rgba(0.91, 0.93, 0.94, 0.09)
    readonly property color hairlineStrong: Qt.rgba(0.91, 0.93, 0.94, 0.18)
    // Inks
    readonly property color moon: "#E8EEF0"
    readonly property color mist: "#9DB3B2"
    readonly property color fog: "#6E8886"
    readonly property color jade: "#6FB7A1"
    readonly property color jadeDeep: "#2F6F60"
    readonly property color antler: "#E3B862"
    readonly property color heather: "#B59AC9"
    readonly property color rose: "#EE7C86"

    // Type: Schibsted Grotesk for the interface, Instrument Serif for the
    // few display moments, JetBrains Mono only inside terminals.
    readonly property string sans: "Schibsted Grotesk"
    readonly property string serif: "Instrument Serif"
    readonly property string mono: "JetBrains Mono"
    readonly property int small: 12
    readonly property int body: 14
    readonly property int lead: 17
    readonly property int title: 22
    readonly property int display: 44

    // Shape: radius follows hierarchy. Windows are the largest objects.
    readonly property int radiusWindow: 14
    readonly property int radiusPanel: 12
    readonly property int radiusControl: 8

    // Motion. Calm stops the terrain drift and shortens transitions.
    property bool calm: false
    property int density: 18
    readonly property int quick: calm ? 0 : 140
    readonly property int smooth: calm ? 0 : 260

    function stateColor(state) {
        switch (state) {
        case "running":
        case "starting":
        case "resuming":
            return jade;
        case "waiting_for_approval":
        case "waiting_for_tool":
            return antler;
        case "failed":
            return rose;
        case "paused":
        case "pausing":
        case "waiting_for_inference":
            return heather;
        default:
            return mist;
        }
    }
    function stateLabel(state) {
        const labels = {
            created: "Created",
            preparing: "Preparing",
            starting: "Starting",
            running: "Running",
            waiting_for_inference: "Thinking",
            waiting_for_tool: "Using a tool",
            waiting_for_approval: "Needs approval",
            pausing: "Pausing",
            paused: "Paused",
            resuming: "Resuming",
            completing: "Finishing",
            completed: "Done",
            failed: "Failed",
            cancelled: "Stopped",
            recovering: "Recovering"
        };
        return labels[state] || state;
    }
    function bytes(v) {
        if (!Number.isFinite(v) || v < 0)
            return "—";
        if (v >= 1073741824)
            return (v / 1073741824).toFixed(1) + " GB";
        if (v >= 1048576)
            return Math.round(v / 1048576) + " MB";
        return Math.round(v / 1024) + " KB";
    }
}
