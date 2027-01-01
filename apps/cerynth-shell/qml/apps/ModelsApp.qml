import QtQuick
import QtQuick.Controls.Basic

// What agents can think with: local models, installed harnesses, the
// inference queue and the GPU.
Rectangle {
    id: app
    property Item desk: null
    color: Theme.night
    radius: Theme.radiusWindow
    readonly property var view: desk ? desk.view : ({})
    component Heading: Text {
        color: Theme.moon
        font.family: Theme.sans
        font.pixelSize: Theme.lead
        font.weight: Font.DemiBold
        topPadding: 12
        bottomPadding: 4
    }
    component Row2: Item {
        id: line
        property string label
        property string value
        property color rightColor: Theme.mist
        width: parent ? parent.width : 300
        height: 40
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: line.label
            color: Theme.moon
            font.family: Theme.sans
            font.pixelSize: Theme.body
            elide: Text.ElideRight
            width: parent.width - rightText.implicitWidth - 20
        }
        Text {
            id: rightText
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: line.value
            color: line.rightColor
            font.family: Theme.sans
            font.pixelSize: Theme.small + 1
        }
        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: 1
            color: Theme.hairline
        }
    }
    ScrollView {
        anchors.fill: parent
        contentWidth: availableWidth
        clip: true
        Row {
            x: 32
            width: app.width - 64
            topPadding: 26
            bottomPadding: 26
            spacing: 36
            Column {
                width: (parent.width - 36) * 0.55
                Text {
                    text: "Models"
                    color: Theme.moon
                    font.family: Theme.serif
                    font.pixelSize: 40
                }
                Heading {
                    text: "On this computer"
                }
                Text {
                    visible: !app.view.models
                    width: parent.width
                    wrapMode: Text.Wrap
                    text: app.view.modelsError ? "The model service is not answering (" + app.view.modelsError + "). Start Ollama to use local models." : "Looking for local models…"
                    color: Theme.antler
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                }
                Repeater {
                    model: app.view.models || []
                    delegate: Row2 {
                        required property var modelData
                        label: modelData.name
                        value: Theme.bytes(modelData.size)
                    }
                }
                Heading {
                    text: "Agent harnesses"
                }
                Repeater {
                    model: app.view.adapters || []
                    delegate: Row2 {
                        required property var modelData
                        label: modelData.name
                        value: modelData.installed ? [modelData.version, modelData.authentication].filter(x => x && x !== "[redacted]").join(", ") || "Installed" : "Not installed"
                        rightColor: modelData.installed ? Theme.jade : Theme.fog
                    }
                }
            }
            Column {
                width: (parent.width - 36) * 0.45
                spacing: 14
                topPadding: 60
                Heading {
                    text: "Inference"
                }
                Row {
                    spacing: 28
                    Repeater {
                        model: [
                            {
                                n: app.view.inference ? app.view.inference.active_requests : "—",
                                label: "answering"
                            },
                            {
                                n: app.view.inference ? app.view.inference.admitted_and_waiting_requests : "—",
                                label: "waiting"
                            },
                            {
                                n: app.view.inference ? app.view.inference.model_residency_holds : "—",
                                label: "models held"
                            }
                        ]
                        delegate: Column {
                            required property var modelData
                            Text {
                                text: modelData.n
                                color: Theme.moon
                                font.family: Theme.serif
                                font.pixelSize: 44
                            }
                            Text {
                                text: modelData.label
                                color: Theme.mist
                                font.family: Theme.sans
                                font.pixelSize: Theme.small
                            }
                        }
                    }
                }
                Heading {
                    text: "Graphics"
                }
                Repeater {
                    model: app.view.devices || []
                    delegate: Meter {
                        required property var modelData
                        width: parent.width
                        label: modelData.name
                        detail: Theme.bytes(modelData.used_bytes) + " of " + Theme.bytes(modelData.total_bytes)
                        value: modelData.total_bytes ? modelData.used_bytes / modelData.total_bytes : -1
                        tone: Theme.heather
                    }
                }
                Text {
                    visible: !(app.view.devices || []).length
                    text: "No GPU reported."
                    color: Theme.mist
                    font.family: Theme.sans
                    font.pixelSize: Theme.body
                }
                Repeater {
                    model: app.view.jobs || []
                    delegate: Text {
                        required property var modelData
                        width: parent.width
                        wrapMode: Text.Wrap
                        text: app.desk.sessionName(modelData.request.session_id) + " holds " + Theme.bytes(modelData.request.memory_bytes) + " of video memory (" + modelData.state + ")"
                        color: Theme.moon
                        font.family: Theme.sans
                        font.pixelSize: Theme.small + 1
                    }
                }
                Text {
                    width: parent.width
                    wrapMode: Text.Wrap
                    topPadding: 8
                    text: "GPU shares are agreed between agents, not enforced by the hardware."
                    color: Theme.fog
                    font.family: Theme.sans
                    font.pixelSize: Theme.small
                }
            }
        }
    }
}
