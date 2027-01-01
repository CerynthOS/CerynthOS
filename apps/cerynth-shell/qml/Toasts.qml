import QtQuick

// Notifications under the top bar on the right. Requests stay until they are
// handled or twenty seconds pass; everything else leaves after six.
Item {
    id: toasts
    required property Item desk
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.topMargin: 46
    anchors.rightMargin: 12
    width: 360
    height: parent.height
    z: 1800
    visible: !desk.locked && !desk.sheetOpen && !desk.menuOpen
    ListModel {
        id: model
    }
    property var actions: ({})
    property int serial: 0
    function push(title, body, tone, action) {
        const id = ++serial;
        if (action)
            actions[id] = action;
        model.insert(0, {
            uid: id,
            title: title,
            body: body || "",
            tone: tone || "info"
        });
        while (model.count > 4)
            model.remove(model.count - 1);
    }
    function dismiss(uid) {
        for (let i = 0; i < model.count; ++i)
            if (model.get(i).uid === uid) {
                model.remove(i);
                break;
            }
        delete actions[uid];
    }
    ListView {
        anchors.fill: parent
        spacing: 10
        interactive: false
        model: model
        add: Transition {
            NumberAnimation {
                property: "x"
                from: 380
                duration: Theme.smooth
                easing.type: Easing.OutCubic
            }
        }
        remove: Transition {
            NumberAnimation {
                property: "opacity"
                to: 0
                duration: Theme.quick
            }
        }
        displaced: Transition {
            NumberAnimation {
                property: "y"
                duration: Theme.quick
            }
        }
        delegate: Glass {
            id: toast
            required property int uid
            required property string title
            required property string body
            required property string tone
            readonly property color accent: tone === "attention" ? Theme.antler : tone === "danger" ? Theme.rose : Theme.jade
            strong: true
            width: 360
            height: content.implicitHeight + 28
            Rectangle {
                x: 0
                y: 14
                width: 3
                height: parent.height - 28
                radius: 1.5
                color: toast.accent
            }
            Column {
                id: content
                x: 18
                y: 14
                width: parent.width - 36
                spacing: 4
                Text {
                    width: parent.width
                    wrapMode: Text.Wrap
                    text: toast.title
                    color: Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                    font.weight: Font.DemiBold
                }
                Text {
                    visible: toast.body !== ""
                    width: parent.width
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    text: toast.body
                    color: Theme.mist
                    font.family: Theme.sans
                    font.pixelSize: Theme.small + 1
                }
                Text {
                    visible: !!toasts.actions[toast.uid]
                    topPadding: 4
                    text: toast.tone === "attention" ? "Review" : "Open"
                    color: toast.accent
                    font.family: Theme.sans
                    font.pixelSize: Theme.small + 1
                    font.weight: Font.DemiBold
                }
            }
            TapHandler {
                onTapped: {
                    const act = toasts.actions[toast.uid];
                    toasts.dismiss(toast.uid);
                    if (act)
                        act();
                }
            }
            Timer {
                running: true
                interval: toast.tone === "attention" ? 20000 : 6000
                onTriggered: toasts.dismiss(toast.uid)
            }
        }
    }
}
