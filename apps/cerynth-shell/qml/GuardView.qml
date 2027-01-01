import QtQuick
import QtQuick.Controls.Basic

// Guard's view of the desktop: requests waiting for the person, standing
// permissions, paused agents. Used by the side sheet and the Approvals app.
ScrollView {
    id: view
    required property Item desk
    readonly property var guard: desk.guard
    contentWidth: availableWidth
    clip: true
    component Heading: Text {
        color: Theme.moon
        font.family: Theme.sans
        font.pixelSize: Theme.body
        font.weight: Font.DemiBold
        topPadding: 8
    }
    component Quiet: Text {
        width: parent ? parent.width : 300
        wrapMode: Text.Wrap
        color: Theme.mist
        font.family: Theme.sans
        font.pixelSize: Theme.small + 1
        lineHeight: 1.25
    }
    Column {
        width: view.availableWidth
        spacing: 12
        Quiet {
            visible: !view.guard
            text: "Guard is not running, so agents get no approvals. Start it with scripts/guard/install-user.sh; the desktop connects by itself."
            color: Theme.antler
        }
        Heading {
            visible: !!view.guard
            text: view.desk.pending.length ? "Waiting for you" : "Nothing is waiting for you"
        }
        Quiet {
            visible: !!view.guard && view.desk.pending.length === 0
            text: "When an agent needs permission for something outside its sandbox, the request appears here and on the terrain."
        }
        Repeater {
            model: view.desk.pending
            delegate: ApprovalCard {
                required property var modelData
                item: modelData
                desk: view.desk
            }
        }
        Quiet {
            visible: !!view.guard && !!view.guard.status
            text: view.guard ? view.guard.status : ""
        }
        Heading {
            visible: !!view.guard
            text: "Standing permissions"
        }
        Quiet {
            visible: !!view.guard && (view.guard.grants || []).length === 0
            text: "None. Allowing something for a task or session adds it here."
        }
        Repeater {
            model: view.guard ? view.guard.grants || [] : []
            delegate: Rectangle {
                id: grant
                required property var modelData
                width: parent ? parent.width : 300
                height: 62
                radius: Theme.radiusControl
                color: Qt.rgba(1, 1, 1, 0.035)
                border.color: Theme.hairline
                Column {
                    x: 14
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - 120
                    spacing: 3
                    Text {
                        width: parent.width
                        elide: Text.ElideRight
                        text: grant.modelData.kind + "  " + grant.modelData.target
                        color: Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: Theme.body
                    }
                    Text {
                        width: parent.width
                        elide: Text.ElideRight
                        text: view.desk.sessionName(grant.modelData.session) + ", for this " + grant.modelData.scope + ", used " + grant.modelData.uses + (grant.modelData.uses === 1 ? " time" : " times")
                        color: Theme.mist
                        font.family: Theme.sans
                        font.pixelSize: Theme.small
                    }
                }
                Btn {
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Revoke"
                    onClicked: view.guard.revokeGrant(grant.modelData.id)
                }
            }
        }
        Heading {
            visible: !!view.guard && Object.keys(view.guard.paused || {}).length > 0
            text: "Paused agents"
        }
        Repeater {
            model: view.guard ? Object.keys(view.guard.paused || {}) : []
            delegate: Rectangle {
                id: pausedRow
                required property string modelData
                width: parent ? parent.width : 300
                height: 52
                radius: Theme.radiusControl
                color: Qt.rgba(0.71, 0.6, 0.79, 0.08)
                border.color: Qt.rgba(0.71, 0.6, 0.79, 0.3)
                Text {
                    x: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: view.desk.sessionName(pausedRow.modelData)
                    color: Theme.moon
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                }
                Btn {
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    glyph: "play"
                    text: "Resume"
                    onClicked: view.guard.resume(pausedRow.modelData)
                }
            }
        }
        Item {
            width: 1
            height: 12
        }
    }
}
