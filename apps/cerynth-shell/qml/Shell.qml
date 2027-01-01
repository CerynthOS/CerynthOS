import QtQuick
import QtQuick.Window
import QtWayland.Compositor
import QtWayland.Compositor.XdgShell
import Cerynth.Native

// The compositor. Real Wayland applications become windows of the Cerynth
// desktop next to the built-in agent apps. Nested in another desktop it is a
// window; started from a display manager (eglfs) it owns the screen.
WaylandCompositor {
    id: compositor
    property bool fullscreen: false
    socketName: Native.socketName

    WaylandOutput {
        id: output
        sizeFollowsWindow: true
        window: Window {
            id: screen
            width: 1600
            height: 1000
            minimumWidth: 960
            minimumHeight: 620
            visible: true
            visibility: compositor.fullscreen ? Window.FullScreen : Window.AutomaticVisibility
            title: "Cerynth"
            color: Theme.night
            Desktop {
                id: desktop
                anchors.fill: parent
                surfaceComponent: surfaceItem
            }
        }
    }

    Component {
        id: surfaceItem
        ShellSurfaceItem {
            property Item frame: null
            autoCreatePopupItems: true
            onSurfaceDestroyed: {
                bufferLocked = true;
                if (frame)
                    frame.desk.removeFrame(frame);
            }
        }
    }

    XdgShell {
        onToplevelCreated: (toplevel, xdgSurface) => desktop.addSurface(xdgSurface, toplevel)
    }
    XdgDecorationManagerV1 {
        preferredMode: XdgToplevel.ServerSideDecoration
    }
    TextInputManager {}
    QtTextInputMethodManager {}
}
