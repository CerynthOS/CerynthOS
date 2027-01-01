import QtQuick

// A shell glyph from icons/, drawn in `color` at device resolution.
Image {
    id: icon
    property string name
    property color color: Theme.moon
    property int size: 20
    width: size
    height: size
    readonly property string hex: color.toString().slice(1)
    source: name ? "image://glyph/" + name + "/" + (color.a < 1 ? Math.round(color.a * 255).toString(16).padStart(2, "0") + hex.slice(-6) : hex) : ""
    sourceSize: Qt.size(size * Screen.devicePixelRatio, size * Screen.devicePixelRatio)
    smooth: true
    cache: true
}
