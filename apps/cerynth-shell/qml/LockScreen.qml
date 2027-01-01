import QtQuick
import QtQuick.Effects
import Cerynth.Native

// Meta+L. The terrain dims, the time takes the screen, and only the
// account password brings the desktop back. Agents keep working.
Item {
    id: lock
    required property Item desk
    anchors.fill: parent
    z: 5000
    visible: opacity > 0
    opacity: desk.locked ? 1 : 0
    Behavior on opacity {
        NumberAnimation {
            duration: Theme.smooth
        }
    }
    property string error: ""
    property date now: new Date()
    onVisibleChanged: if (visible) {
        password.text = "";
        error = "";
        password.forceActiveFocus();
    }
    Timer {
        interval: 1000
        running: lock.visible
        repeat: true
        onTriggered: lock.now = new Date()
    }
    Connections {
        target: Native.auth
        function onSucceeded() {
            lock.desk.locked = false;
            password.text = "";
            lock.desk.focusTop();
        }
        function onRejected(message) {
            lock.error = message === "Authentication failure" ? "That password is not right. Try again." : message;
            password.text = "";
            password.forceActiveFocus();
        }
    }
    // Swallow every pointer event while locked.
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onClicked: password.forceActiveFocus()
    }
    MultiEffect {
        anchors.fill: parent
        source: lock.desk.scene
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 1.0
        blurMax: 64
        visible: GraphicsInfo.api !== GraphicsInfo.Software
    }
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop {
                position: 0
                color: Qt.rgba(0.05, 0.09, 0.11, 0.55)
            }
            GradientStop {
                position: 1
                color: Qt.rgba(0.05, 0.09, 0.11, 0.9)
            }
        }
    }
    Column {
        anchors.horizontalCenter: parent.horizontalCenter
        y: parent.height * 0.18
        spacing: 0
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: lock.now.toLocaleTimeString(Qt.locale(), "HH:mm")
            color: Theme.moon
            font.family: Theme.serif
            font.pixelSize: Math.min(220, lock.height * 0.24)
            font.features: {
                "lnum": 1
            }
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: lock.now.toLocaleDateString(Qt.locale(), "dddd d MMMM")
            color: Theme.mist
            font.family: Theme.serif
            font.italic: true
            font.pixelSize: 30
        }
    }
    Column {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: parent.height * 0.14
        spacing: 14
        width: 340
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            width: 72
            height: 72
            radius: 36
            color: Theme.heather
            Text {
                anchors.centerIn: parent
                text: (Native.system.fullName || "?").charAt(0).toUpperCase()
                color: Theme.night
                font.family: Theme.serif
                font.pixelSize: 40
            }
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: Native.system.fullName
            color: Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.lead
            font.weight: Font.Medium
        }
        Field {
            id: password
            width: parent.width
            echoMode: TextInput.Password
            placeholderText: Native.auth.busy ? "Checking…" : "Password"
            enabled: !Native.auth.busy
            Accessible.name: "Password"
            onAccepted: if (text.length)
                Native.auth.check(text)
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: lock.error || (lock.desk.spots.length ? lock.desk.spots.length + (lock.desk.spots.length === 1 ? " agent keeps" : " agents keep") + " working while locked." + (lock.desk.pending.length ? " " + lock.desk.pending.length + " waiting for you." : "") : "")
            color: lock.error ? Theme.rose : lock.desk.pending.length ? Theme.antler : Theme.mist
            font.family: Theme.sans
            font.pixelSize: Theme.small + 1
        }
    }
}
