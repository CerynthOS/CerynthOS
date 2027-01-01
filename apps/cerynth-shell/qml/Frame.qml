import QtQuick
import QtQuick.Effects
import Cerynth.Native

// One window: a built-in app (`content`) or a Wayland client (`surface`,
// provided by Shell.qml through desk.surfaceComponent). The frame owns
// position, size, stacking, minimize, maximize, snapping and close.
Item {
    id: frame
    required property Item desk
    property string kind: "app"
    property string appKey: kind === "surface" ? "wl:" + clientId : ""
    property Component content: null
    property var contentProps: ({})
    property var shellSurface: null
    property var toplevel: null
    // Wayland clients send their app id after the window exists, so the
    // desktop entry (name, icon) is looked up whenever it arrives.
    readonly property string clientId: toplevel ? toplevel.appId || "" : ""
    readonly property var entry: kind === "surface" ? Native.apps.find(clientId) : ({})
    property string title: toplevel ? (toplevel.title || appName) : ""
    property string appName: kind === "surface" ? (entry.name || clientId || "Application") : ""
    property string glyph: ""
    property string iconSource: kind === "surface" ? "image://icon/" + (entry.icon || clientId || "application-x-executable") : ""
    property int workspace: 0
    property bool minimized: false
    property bool maximized: false
    property string snapped: ""
    readonly property bool active: desk.activeFrame === frame
    readonly property bool decorated: kind === "app" || !toplevel || toplevel.decorationMode !== 1
    readonly property int bar: decorated ? 40 : 0
    property rect restoreRect: Qt.rect(0, 0, 0, 0)
    property Item surfaceItem: body.item && kind === "surface" ? body.item : null
    readonly property int minW: 360
    readonly property int minH: 240

    visible: workspace === desk.workspace && !minimized
    opacity: 0
    scale: 0.965
    transformOrigin: Item.Bottom
    Component.onCompleted: {
        opacity = 1;
        scale = 1;
    }
    Behavior on opacity {
        NumberAnimation {
            duration: Theme.smooth
            easing.type: Easing.OutCubic
        }
    }
    Behavior on scale {
        NumberAnimation {
            duration: Theme.smooth
            easing.type: Easing.OutCubic
        }
    }
    Behavior on x {
        enabled: frame.animateGeometry
        NumberAnimation {
            duration: Theme.smooth
            easing.type: Easing.OutCubic
        }
    }
    Behavior on y {
        enabled: frame.animateGeometry
        NumberAnimation {
            duration: Theme.smooth
            easing.type: Easing.OutCubic
        }
    }
    Behavior on width {
        enabled: frame.animateGeometry && frame.kind === "app"
        NumberAnimation {
            duration: Theme.smooth
            easing.type: Easing.OutCubic
        }
    }
    Behavior on height {
        enabled: frame.animateGeometry && frame.kind === "app"
        NumberAnimation {
            duration: Theme.smooth
            easing.type: Easing.OutCubic
        }
    }
    property bool animateGeometry: false

    // Surfaces size themselves; the frame follows their buffer.
    Binding {
        when: frame.surfaceItem !== null
        frame.width: frame.surfaceItem ? frame.surfaceItem.width : frame.width
    }
    Binding {
        when: frame.surfaceItem !== null
        frame.height: frame.surfaceItem ? frame.surfaceItem.height + frame.bar : frame.height
    }

    function place(rect, animate) {
        animateGeometry = !!animate;
        x = rect.x;
        y = rect.y;
        if (kind === "surface" && toplevel)
            toplevel.sendResizing(Qt.size(Math.max(minW, rect.width), Math.max(minH, rect.height - bar)));
        else {
            width = Math.max(minW, rect.width);
            height = Math.max(minH, rect.height);
        }
        settle.restart();
    }
    Timer {
        id: settle
        interval: Theme.smooth + 20
        onTriggered: frame.animateGeometry = false
    }
    function remember() {
        if (!maximized && !snapped)
            restoreRect = Qt.rect(x, y, width, height);
    }
    function toggleMaximize() {
        if (maximized || snapped) {
            maximized = false;
            snapped = "";
            if (kind === "surface" && toplevel)
                toplevel.sendUnmaximized(Qt.size(restoreRect.width, restoreRect.height - bar));
            place(restoreRect, true);
        } else {
            remember();
            maximized = true;
            const area = desk.workArea;
            if (kind === "surface" && toplevel)
                toplevel.sendMaximized(Qt.size(area.width, area.height - bar));
            place(area, true);
        }
    }
    function snap(side) {
        if (side === "top")
            return maximized ? undefined : toggleMaximize();
        remember();
        maximized = false;
        snapped = side;
        const a = desk.workArea;
        const half = Math.round(a.width / 2);
        place(Qt.rect(side === "left" ? a.x : a.x + half, a.y, half, a.height), true);
    }
    function close() {
        if (kind === "surface" && toplevel)
            toplevel.sendClose();
        else
            desk.removeFrame(frame);
    }
    function focusContent() {
        if (surfaceItem)
            surfaceItem.takeFocus();
        else if (body.item)
            body.item.forceActiveFocus();
    }

    // Shadow and body
    RectangularShadow {
        anchors.fill: chrome
        radius: chrome.radius
        blur: frame.active ? 48 : 28
        spread: 0
        offset.y: frame.active ? 18 : 10
        color: Qt.rgba(0.02, 0.05, 0.06, frame.active ? 0.62 : 0.42)
        visible: !frame.maximized
    }
    Rectangle {
        id: chrome
        anchors.fill: parent
        radius: frame.maximized ? 0 : Theme.radiusWindow
        color: Theme.night
        border.color: frame.active ? Qt.rgba(0.44, 0.72, 0.63, 0.35) : Theme.hairline
        border.width: 1
    }
    // Title bar
    Item {
        id: titleBar
        visible: frame.decorated
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: frame.bar
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: chrome.radius
            color: frame.active ? Theme.moss : Qt.rgba(0.13, 0.21, 0.22, 1)
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: parent.radius
                color: parent.color
            }
        }
        Row {
            anchors.left: parent.left
            anchors.leftMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            spacing: 9
            Icon {
                visible: frame.glyph !== ""
                name: frame.glyph
                size: 17
                color: frame.active ? Theme.jade : Theme.mist
                anchors.verticalCenter: parent.verticalCenter
            }
            Image {
                visible: frame.glyph === "" && frame.iconSource !== ""
                source: frame.iconSource
                sourceSize: Qt.size(36, 36)
                width: 18
                height: 18
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: frame.title
                color: frame.active ? Theme.moon : Theme.mist
                font.family: Theme.sans
                font.pixelSize: 13
                font.weight: Font.Medium
                elide: Text.ElideRight
                width: Math.min(implicitWidth, titleBar.width - 160)
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        MouseArea {
            id: mover
            anchors.fill: parent
            anchors.rightMargin: 110
            property point grab
            property bool dragging: false
            onPressed: mouse => {
                frame.desk.focusFrame(frame);
                grab = Qt.point(mouse.x, mouse.y);
                dragging = false;
            }
            onPositionChanged: mouse => {
                const p = mapToItem(frame.desk, mouse.x, mouse.y);
                if (!dragging && Math.abs(mouse.x - grab.x) + Math.abs(mouse.y - grab.y) < 4)
                    return;
                if (!dragging && (frame.maximized || frame.snapped)) {
                    // Pull a maximized window back to its own size under the pointer.
                    const w = frame.restoreRect.width || 900;
                    frame.maximized = false;
                    frame.snapped = "";
                    if (frame.kind === "surface" && frame.toplevel)
                        frame.toplevel.sendUnmaximized(Qt.size(w, frame.restoreRect.height - frame.bar));
                    else {
                        frame.width = w;
                        frame.height = frame.restoreRect.height || 600;
                    }
                    grab = Qt.point(Math.min(grab.x, w / 2), grab.y);
                }
                dragging = true;
                frame.x = p.x - grab.x;
                frame.y = Math.max(frame.desk.workArea.y, p.y - grab.y);
                frame.desk.snapHint = p.x < 6 ? "left" : p.x > frame.desk.width - 6 ? "right" : p.y < frame.desk.workArea.y + 4 ? "top" : "";
            }
            onReleased: {
                if (dragging && frame.desk.snapHint)
                    frame.snap(frame.desk.snapHint);
                frame.desk.snapHint = "";
                dragging = false;
            }
            onDoubleClicked: frame.toggleMaximize()
        }
        Row {
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4
            Repeater {
                model: [
                    {
                        glyph: "minimize",
                        tip: "Minimize"
                    },
                    {
                        glyph: frame.maximized ? "restore" : "maximize",
                        tip: "Maximize"
                    },
                    {
                        glyph: "close",
                        tip: "Close"
                    }
                ]
                delegate: Rectangle {
                    id: control
                    required property var modelData
                    required property int index
                    width: 28
                    height: 24
                    radius: 7
                    color: hover.hovered ? (index === 2 ? Theme.rose : Qt.rgba(1, 1, 1, 0.1)) : "transparent"
                    Icon {
                        anchors.centerIn: parent
                        name: control.modelData.glyph
                        size: 14
                        color: hover.hovered && control.index === 2 ? Theme.night : frame.active ? Theme.moon : Theme.fog
                    }
                    HoverHandler {
                        id: hover
                    }
                    TapHandler {
                        onTapped: control.index === 0 ? frame.desk.minimize(frame) : control.index === 1 ? frame.toggleMaximize() : frame.close()
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: modelData.tip
                }
            }
        }
    }
    // Content
    Loader {
        id: body
        // A client surface keeps its own size; the frame follows it.
        anchors.left: parent.left
        anchors.right: frame.kind === "app" ? parent.right : undefined
        anchors.top: parent.top
        anchors.topMargin: frame.bar
        anchors.bottom: frame.kind === "app" ? parent.bottom : undefined
        anchors.leftMargin: frame.kind === "app" ? 1 : 0
        anchors.rightMargin: frame.kind === "app" ? 1 : 0
        anchors.bottomMargin: frame.kind === "app" ? 1 : 0
        sourceComponent: frame.kind === "app" ? frame.content : frame.desk.surfaceComponent
        onLoaded: {
            if (frame.kind === "surface") {
                item.shellSurface = frame.shellSurface;
                item.moveItem = frame;
                item.frame = frame;
            } else {
                for (const key in frame.contentProps)
                    item[key] = frame.contentProps[key];
                if (item.desk !== undefined)
                    item.desk = frame.desk;
            }
        }
    }
    // Clicking anywhere focuses the window without stealing the click.
    TapHandler {
        gesturePolicy: TapHandler.DragThreshold
        grabPermissions: PointerHandler.ApprovesTakeOverByAnything
        onPressedChanged: if (pressed)
            frame.desk.focusFrame(frame)
    }
    // Resize handles on edges and corners.
    Repeater {
        model: frame.maximized ? [] : ["l", "r", "t", "b", "tl", "tr", "bl", "br"]
        delegate: MouseArea {
            id: grip
            required property string modelData
            readonly property bool atLeft: modelData.indexOf("l") >= 0
            readonly property bool atRight: modelData.indexOf("r") >= 0
            readonly property bool atTop: modelData.indexOf("t") >= 0
            readonly property bool atBottom: modelData.indexOf("b") >= 0
            readonly property int edge: 6
            x: atLeft ? -edge : atRight ? frame.width - edge : edge
            y: atTop ? -edge : atBottom ? frame.height - edge : edge
            width: atLeft || atRight ? edge * 2 : frame.width - edge * 2
            height: atTop || atBottom ? edge * 2 : frame.height - edge * 2
            cursorShape: (atLeft && atTop) || (atRight && atBottom) ? Qt.SizeFDiagCursor : (atRight && atTop) || (atLeft && atBottom) ? Qt.SizeBDiagCursor : atLeft || atRight ? Qt.SizeHorCursor : Qt.SizeVerCursor
            property rect start
            property point origin
            onPressed: mouse => {
                frame.desk.focusFrame(frame);
                frame.snapped = "";
                start = Qt.rect(frame.x, frame.y, frame.width, frame.height);
                origin = mapToItem(frame.desk, mouse.x, mouse.y);
            }
            onPositionChanged: mouse => {
                const p = mapToItem(frame.desk, mouse.x, mouse.y);
                const dx = p.x - origin.x, dy = p.y - origin.y;
                let r = Qt.rect(start.x, start.y, start.width, start.height);
                if (atRight)
                    r.width = Math.max(frame.minW, start.width + dx);
                if (atBottom)
                    r.height = Math.max(frame.minH, start.height + dy);
                if (atLeft) {
                    r.width = Math.max(frame.minW, start.width - dx);
                    r.x = start.x + start.width - r.width;
                }
                if (atTop) {
                    r.height = Math.max(frame.minH, start.height - dy);
                    r.y = start.y + start.height - r.height;
                }
                frame.place(r, false);
            }
        }
    }
}
