import QtQuick

// Meta+A: Guard slides in from the right over whatever is open.
Item {
    id: sheet
    required property Item desk
    anchors.fill: parent
    z: 1500
    visible: desk.sheetOpen || panel.x < width
    TapHandler {
        enabled: sheet.desk.sheetOpen
        onTapped: sheet.desk.sheetOpen = false
    }
    Glass {
        id: panel
        strong: true
        width: Math.min(440, sheet.width - 40)
        y: 44
        height: sheet.height - 44 - 8
        x: sheet.desk.sheetOpen ? sheet.width - width - 8 : sheet.width + 8
        Behavior on x {
            NumberAnimation {
                duration: Theme.smooth
                easing.type: Easing.OutCubic
            }
        }
        TapHandler {}
        Row {
            id: header
            x: 20
            y: 18
            spacing: 10
            Icon {
                name: "guard"
                size: 24
                color: sheet.desk.pending.length ? Theme.antler : Theme.jade
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: "Guard"
                color: Theme.moon
                font.family: Theme.serif
                font.pixelSize: 32
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        Btn {
            anchors.right: parent.right
            anchors.rightMargin: 14
            y: 18
            text: "Close"
            onClicked: sheet.desk.sheetOpen = false
        }
        GuardView {
            desk: sheet.desk
            x: 20
            y: 74
            width: parent.width - 40
            height: parent.height - 90
        }
    }
    Keys.onEscapePressed: desk.sheetOpen = false
}
