import QtQuick

// Alt+Tab: windows of this workspace, most recent first.
Item {
    id: switcher
    required property Item desk
    anchors.fill: parent
    z: 2100
    visible: false
    property var order: []
    property int index: 0
    function step(direction) {
        if (!visible) {
            order = desk.frames.filter(f => f.workspace === desk.workspace).sort((a, b) => (b.minimized ? -1 : b.z) - (a.minimized ? -1 : a.z));
            if (order.length < 2 && !(order.length === 1 && order[0].minimized))
                return;
            index = 0;
            visible = true;
        }
        index = (index + direction + order.length) % order.length;
    }
    function commit() {
        if (!visible)
            return;
        visible = false;
        const f = order[index];
        if (f)
            desk.show(f);
    }
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0.05, 0.09, 0.1, 0.35)
    }
    Glass {
        anchors.centerIn: parent
        strong: true
        width: Math.min(parent.width - 80, row.implicitWidth + 36)
        height: 168
        Row {
            id: row
            anchors.centerIn: parent
            spacing: 10
            Repeater {
                model: switcher.order
                delegate: Rectangle {
                    id: tile
                    required property Item modelData
                    required property int index
                    width: 132
                    height: 132
                    radius: Theme.radiusPanel
                    color: switcher.index === index ? Qt.rgba(0.44, 0.72, 0.63, 0.16) : Qt.rgba(1, 1, 1, 0.03)
                    border.color: switcher.index === index ? Theme.jade : Theme.hairline
                    Icon {
                        visible: tile.modelData.glyph !== ""
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 28
                        name: tile.modelData.glyph
                        size: 40
                        color: switcher.index === tile.index ? Theme.jade : Theme.moon
                    }
                    Image {
                        visible: tile.modelData.glyph === ""
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 26
                        source: tile.modelData.iconSource
                        sourceSize: Qt.size(88, 88)
                        width: 44
                        height: 44
                    }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 88
                        width: parent.width - 16
                        horizontalAlignment: Text.AlignHCenter
                        text: tile.modelData.title
                        elide: Text.ElideRight
                        color: Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: 13
                    }
                }
            }
        }
    }
}
