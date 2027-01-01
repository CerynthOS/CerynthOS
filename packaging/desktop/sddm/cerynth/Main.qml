import QtQuick
import QtQuick.Controls.Basic

// Cerynth sign-in for SDDM (Qt 6 greeter). Uses SDDM's context objects:
// sddm, userModel, sessionModel, config. No C++ from the shell is needed.
Rectangle {
    id: root
    width: 1600
    height: 1000
    color: "#17262B"

    readonly property color moon: "#E8EEF0"
    readonly property color mist: "#9DB3B2"
    readonly property color fog: "#6E8886"
    readonly property color jade: "#6FB7A1"
    readonly property color antler: "#E3B862"
    readonly property color heather: "#B59AC9"
    readonly property color rose: "#EE7C86"
    property int userIndex: userModel.lastIndex >= 0 ? userModel.lastIndex : 0
    property int sessionIndex: sessionModel.lastIndex >= 0 ? sessionModel.lastIndex : 0
    property string message: ""
    property bool busy: false
    property date now: new Date()

    FontLoader {
        id: serif
        source: "fonts/InstrumentSerif-Regular.ttf"
    }
    FontLoader {
        id: serifItalic
        source: "fonts/InstrumentSerif-Italic.ttf"
    }
    FontLoader {
        id: sans
        source: "fonts/SchibstedGrotesk.ttf"
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: root.now = new Date()
    }
    Connections {
        target: sddm
        function onLoginFailed() {
            root.busy = false;
            root.message = "That password is not right. Try again.";
            password.text = "";
            password.forceActiveFocus();
        }
        function onLoginSucceeded() {
            root.message = "";
        }
    }
    function userAt(i, role) {
        const index = userModel.index(i, 0);
        return userModel.data(index, role);
    }
    function login() {
        if (busy || !password.text)
            return;
        busy = true;
        message = "";
        sddm.login(userList.currentItem ? userList.currentItem.login : "", password.text, root.sessionIndex);
    }

    // Terrain: the desktop's contour shader, with a gradient if it cannot load.
    ShaderEffect {
        id: terrain
        anchors.fill: parent
        fragmentShader: "terrain.frag.qsb"
        property real time: 0
        property real aspect: width / Math.max(1, height)
        property real density: Number(config.density) || 18
        property real glow: 0.8
        property vector4d a0: Qt.vector4d(0.3, 0.42, 0.55, 0)
        property vector4d a1: Qt.vector4d(0.7, 0.6, 0.35, 0)
        property vector4d a2: Qt.vector4d(0, 0, 0, 0)
        property vector4d a3: Qt.vector4d(0, 0, 0, 0)
        property vector4d a4: Qt.vector4d(0, 0, 0, 0)
        property vector4d a5: Qt.vector4d(0, 0, 0, 0)
        property vector4d a6: Qt.vector4d(0, 0, 0, 0)
        property vector4d a7: Qt.vector4d(0, 0, 0, 0)
        NumberAnimation on time {
            from: 0
            to: 3600
            duration: 3600000
            loops: Animation.Infinite
        }
    }
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop {
                position: 0
                color: Qt.rgba(0.05, 0.09, 0.11, 0.25)
            }
            GradientStop {
                position: 1
                color: Qt.rgba(0.05, 0.09, 0.11, 0.8)
            }
        }
    }

    // Time
    Column {
        anchors.horizontalCenter: parent.horizontalCenter
        y: parent.height * 0.12
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.now.toLocaleTimeString(Qt.locale(), "HH:mm")
            color: root.moon
            font.family: serif.name
            font.pixelSize: Math.min(200, root.height * 0.2)
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.now.toLocaleDateString(Qt.locale(), "dddd d MMMM")
            color: root.mist
            font.family: serifItalic.name
            font.italic: true
            font.pixelSize: 28
        }
    }

    // Accounts
    Column {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: parent.height * 0.13
        width: 420
        spacing: 16
        ListView {
            id: userList
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.min(parent.width, count * 108)
            height: 110
            orientation: ListView.Horizontal
            interactive: false
            model: userModel
            currentIndex: root.userIndex
            delegate: Item {
                id: user
                required property int index
                required property string name
                required property string realName
                readonly property string login: name
                readonly property bool current: ListView.isCurrentItem
                width: 108
                height: 110
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: user.current ? 76 : 56
                    height: width
                    radius: width / 2
                    y: user.current ? 0 : 10
                    color: user.current ? root.heather : Qt.rgba(0.71, 0.6, 0.79, 0.35)
                    Behavior on width {
                        NumberAnimation {
                            duration: 200
                        }
                    }
                    Text {
                        anchors.centerIn: parent
                        text: (user.realName || user.name).charAt(0).toUpperCase()
                        color: "#17262B"
                        font.family: serif.name
                        font.pixelSize: parent.width * 0.55
                    }
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 86
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    text: user.realName || user.name
                    color: user.current ? root.moon : root.mist
                    font.family: sans.name
                    font.pixelSize: 14
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: {
                        root.userIndex = user.index;
                        password.forceActiveFocus();
                    }
                }
            }
        }
        TextField {
            id: password
            width: parent.width
            height: 44
            focus: true
            echoMode: TextInput.Password
            placeholderText: root.busy ? "Signing in…" : "Password"
            enabled: !root.busy
            color: root.moon
            placeholderTextColor: root.fog
            font.family: sans.name
            font.pixelSize: 15
            leftPadding: 14
            background: Rectangle {
                radius: 8
                color: Qt.rgba(0, 0, 0, 0.3)
                border.color: password.activeFocus ? root.jade : Qt.rgba(1, 1, 1, 0.18)
            }
            Keys.onReturnPressed: root.login()
            Keys.onEnterPressed: root.login()
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: root.message || (typeof keyboard !== "undefined" && keyboard.capsLock ? "Caps Lock is on" : "")
            color: root.message ? root.rose : root.antler
            font.family: sans.name
            font.pixelSize: 13
        }
    }

    // Session and power
    Row {
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.margins: 24
        spacing: 8
        Repeater {
            model: sessionModel
            delegate: Rectangle {
                id: session
                required property int index
                required property string name
                readonly property bool current: root.sessionIndex === index
                width: label.implicitWidth + 24
                height: 32
                radius: 16
                color: current ? root.moon : "transparent"
                border.color: current ? root.moon : Qt.rgba(1, 1, 1, 0.2)
                Text {
                    id: label
                    anchors.centerIn: parent
                    text: session.name
                    color: session.current ? "#17262B" : root.moon
                    font.family: sans.name
                    font.pixelSize: 13
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: root.sessionIndex = session.index
                }
            }
        }
    }
    Row {
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: 24
        spacing: 8
        Repeater {
            model: [
                {
                    label: "Suspend",
                    can: sddm.canSuspend,
                    act: () => sddm.suspend()
                },
                {
                    label: "Restart",
                    can: sddm.canReboot,
                    act: () => sddm.reboot()
                },
                {
                    label: "Power off",
                    can: sddm.canPowerOff,
                    act: () => sddm.powerOff()
                }
            ]
            delegate: Rectangle {
                id: power
                required property var modelData
                visible: modelData.can
                width: powerLabel.implicitWidth + 24
                height: 32
                radius: 16
                color: area.containsMouse ? Qt.rgba(1, 1, 1, 0.08) : "transparent"
                border.color: Qt.rgba(1, 1, 1, 0.2)
                Text {
                    id: powerLabel
                    anchors.centerIn: parent
                    text: power.modelData.label
                    color: root.moon
                    font.family: sans.name
                    font.pixelSize: 13
                }
                MouseArea {
                    id: area
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: power.modelData.act()
                }
            }
        }
    }
    Component.onCompleted: password.forceActiveFocus()
}
