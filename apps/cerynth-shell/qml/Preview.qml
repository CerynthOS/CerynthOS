import QtQuick
import QtQuick.Window
import Cerynth.Native

// The desktop in an ordinary window on the current desktop. Applications
// started from it open on the host desktop, not inside this window.
Window {
    id: window
    property bool fullscreen: false
    width: 1440
    height: 900
    minimumWidth: 960
    minimumHeight: 620
    visible: true
    visibility: fullscreen ? Window.FullScreen : Window.Windowed
    title: Native.demo ? "Cerynth (demo)" : "Cerynth (preview)"
    color: Theme.night
    Desktop {
        anchors.fill: parent
    }
}
