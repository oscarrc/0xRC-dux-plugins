import QtQuick
import qs.Common
import qs.DCommon.Widgets
import "docker.js" as D

Item {
    id: root

    property var docker
    signal openContainer(string name)

    readonly property real gap: Theme.spacingS
    readonly property real reclaimable: D.sum(docker.unusedImages, "unique") + D.sum(docker.unusedVolumes)
    readonly property var runningSorted: docker.running.slice().sort((a, b) => (docker.stats[b.name]?.cpu ?? 0) - (docker.stats[a.name]?.cpu ?? 0))

    component Stat: Rectangle {
        property string label
        property string value
        property string sub
        property color accent: Theme.surfaceText
        width: (root.width - 3 * root.gap) / 4
        height: 76
        radius: Theme.cornerRadiusL
        color: Theme.surfaceContainerHigh

        Column {
            anchors.fill: parent
            anchors.margins: Theme.spacingM
            anchors.topMargin: Theme.spacingS
            spacing: 0
            StyledText {
                text: label
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }
            StyledText {
                text: value
                font.pixelSize: Theme.fontSizeXLarge
                font.weight: Theme.fontWeightMedium
                color: accent
            }
            StyledText {
                width: parent.width
                elide: Text.ElideRight
                text: sub
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }
        }
    }

    component Meter: Item {
        property string label
        property real pct
        property string valueText
        width: parent.width
        height: 16
        StyledText {
            id: meterLabel
            width: 34
            anchors.verticalCenter: parent.verticalCenter
            text: label
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }
        Rectangle {
            anchors.left: meterLabel.right
            anchors.right: meterValue.left
            anchors.rightMargin: Theme.spacingS
            anchors.verticalCenter: parent.verticalCenter
            height: 4
            radius: 2
            color: Theme.surfaceContainerHighest
            Rectangle {
                width: parent.width * Math.min(100, pct) / 100
                height: parent.height
                radius: parent.radius
                color: pct >= 90 ? Theme.error : pct >= 75 ? Theme.warning : Theme.primary
                Behavior on width { NumberAnimation { duration: 300 } }
            }
        }
        StyledText {
            id: meterValue
            width: 92
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            text: valueText
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceText
        }
    }

    Column {
        id: head
        width: parent.width
        spacing: root.gap

        Row {
            spacing: root.gap
            Stat {
                label: "Containers"
                value: root.docker.running.length + "/" + root.docker.containers.length
                sub: "running"
                accent: root.docker.warn ? Theme.warning : Theme.surfaceText
            }
            Stat {
                label: "Images"
                value: root.docker.images.length
                sub: D.formatSize(D.sum(root.docker.images, "unique"))
            }
            Stat {
                label: "Volumes"
                value: root.docker.volumes.length
                sub: D.formatSize(D.sum(root.docker.volumes))
            }
            Stat {
                label: "Reclaimable"
                value: D.formatSize(root.reclaimable)
                sub: "unused"
                accent: root.reclaimable > 1e9 ? Theme.warning : Theme.surfaceText
            }
        }

        StyledText {
            topPadding: Theme.spacingXS
            text: "Running"
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
            color: Theme.surfaceText
        }
    }

    StyledText {
        anchors.centerIn: list
        visible: root.docker.loaded && root.runningSorted.length === 0
        text: root.docker.available ? "No containers running" : "Docker isn't reachable"
        font.pixelSize: Theme.fontSizeMedium
        color: Theme.surfaceVariantText
    }

    ListView {
        id: list
        anchors.top: head.bottom
        anchors.topMargin: root.gap
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        clip: true
        spacing: root.gap
        model: root.runningSorted

        delegate: Rectangle {
            id: card
            required property var modelData
            readonly property var st: root.docker.stats[modelData.name]
            width: list.width
            height: cardCol.implicitHeight + 2 * Theme.spacingM
            radius: Theme.cornerRadiusL
            color: cardMouse.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh

            MouseArea {
                id: cardMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.openContainer(card.modelData.name)
            }

            Column {
                id: cardCol
                anchors.fill: parent
                anchors.margins: Theme.spacingM
                spacing: Theme.spacingXS

                Row {
                    width: parent.width
                    spacing: Theme.spacingS
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 8
                        height: 8
                        radius: 4
                        color: card.modelData.health === "unhealthy" ? Theme.warning : Theme.success
                    }
                    StyledText {
                        id: nameText
                        text: card.modelData.name
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Theme.fontWeightMedium
                        color: Theme.surfaceText
                    }
                    StyledText {
                        anchors.baseline: nameText.baseline
                        width: parent.width - x
                        elide: Text.ElideRight
                        text: (card.modelData.project ? card.modelData.project + " · " : "") + card.modelData.image
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }
                }

                Meter {
                    label: "CPU"
                    pct: card.st?.cpu ?? 0
                    valueText: card.st ? card.st.cpu.toFixed(1) + "%" : "…"
                }
                Meter {
                    label: "MEM"
                    pct: card.st?.mem ?? 0
                    valueText: card.st ? card.st.memText + " · " + card.st.mem.toFixed(0) + "%" : "…"
                }
            }
        }
    }
}
