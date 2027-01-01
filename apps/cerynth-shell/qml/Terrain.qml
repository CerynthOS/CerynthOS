import QtQuick

// The desktop ground: a live contour map. `spots` are agents as
// {x, y, height, pending} in 0..1 units; at most eight raise hills.
Item {
    id: terrain
    property var spots: []
    property real glow: 1.0
    property real density: Theme.density
    property bool animate: !Theme.calm
    readonly property bool gpu: GraphicsInfo.api !== GraphicsInfo.Software && GraphicsInfo.api !== GraphicsInfo.Unknown
    function spot(i) {
        const s = spots[i];
        return s ? Qt.vector4d(s.x, s.y, s.height, s.pending ? 1 : 0) : Qt.vector4d(0, 0, 0, 0);
    }
    ShaderEffect {
        id: shader
        anchors.fill: parent
        visible: terrain.gpu
        fragmentShader: "qrc:/shaders/terrain.frag.qsb"
        property real time: 0
        property real aspect: width / Math.max(1, height)
        property real density: terrain.density
        property real glow: terrain.glow
        property vector4d a0: terrain.spot(0)
        property vector4d a1: terrain.spot(1)
        property vector4d a2: terrain.spot(2)
        property vector4d a3: terrain.spot(3)
        property vector4d a4: terrain.spot(4)
        property vector4d a5: terrain.spot(5)
        property vector4d a6: terrain.spot(6)
        property vector4d a7: terrain.spot(7)
        NumberAnimation on time {
            running: terrain.gpu && terrain.animate
            from: 0
            to: 3600
            duration: 3600 * 1000
            loops: Animation.Infinite
        }
        Behavior on a0 {
            PropertyAnimation {
                duration: 900
            }
        }
        Behavior on a1 {
            PropertyAnimation {
                duration: 900
            }
        }
        Behavior on a2 {
            PropertyAnimation {
                duration: 900
            }
        }
        Behavior on a3 {
            PropertyAnimation {
                duration: 900
            }
        }
    }
    // Software rendering: the same field, computed once on the CPU.
    Image {
        anchors.fill: parent
        visible: !terrain.gpu
        asynchronous: true
        cache: true
        fillMode: Image.Stretch
        sourceSize: Qt.size(Math.min(1920, Math.max(64, Math.round(terrain.width))), Math.min(1080, Math.max(36, Math.round(terrain.height))))
        source: !terrain.gpu && terrain.width > 0 ? "image://terrain/" + Math.round(terrain.width) + "x" + Math.round(terrain.height) + "/" + Math.round(terrain.density) : ""
        opacity: terrain.glow < 1 ? 0.75 : 1
    }
}
