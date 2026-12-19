import QtQuick
import qs.Common
import qs.DCommon.Widgets
import "docker.js" as D

Item {
    id: root

    property var docker
    property var ctrl

    // Largest first: that's where the space is.
    readonly property var sorted: docker.images.slice().sort((a, b) => b.size - a.size)

    Column {
        id: head
        width: parent.width
        spacing: Theme.spacingS

        StyledText {
            leftPadding: Theme.spacingXS
            text: root.docker.images.length + " images · " + D.formatSize(D.sum(root.docker.images, "unique"))
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
            color: Theme.surfaceText
        }

        Row {
            spacing: Theme.spacingS
            enabled: !root.docker.busy

            DButton {
                variant: "tonal"
                iconName: "cleaning_services"
                text: "Prune dangling (" + D.formatSize(D.sum(root.docker.danglingImages, "unique")) + ")"
                enabled: root.docker.danglingImages.length > 0
                onClicked: root.ctrl.ask("Prune " + root.docker.danglingImages.length + " dangling images?",
                    "Untagged images left behind by rebuilds. Frees about " + D.formatSize(D.sum(root.docker.danglingImages, "unique")) + ".",
                    "Prune", ["image", "prune", "-f"], "Pruning dangling images")
            }
            DButton {
                variant: "tonal"
                danger: true
                iconName: "delete_sweep"
                text: "Prune unused (" + D.formatSize(D.sum(root.docker.unusedImages, "unique")) + ")"
                enabled: root.docker.unusedImages.length > 0
                onClicked: root.ctrl.ask("Remove " + root.docker.unusedImages.length + " unused images?",
                    root.docker.unusedImages.map(i => i.ref === "<none>" ? i.id : i.ref).join(", ")
                        + "\n\nEvery image no container uses. Frees about " + D.formatSize(D.sum(root.docker.unusedImages, "unique"))
                        + "; you'll have to pull or build them again.",
                    "Remove all", ["image", "prune", "-a", "-f"], "Pruning unused images")
            }
        }
    }

    StyledText {
        anchors.centerIn: list
        visible: root.docker.loaded && root.docker.images.length === 0
        text: "No images"
        font.pixelSize: Theme.fontSizeMedium
        color: Theme.surfaceVariantText
    }

    ListView {
        id: list
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingM
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        clip: true
        spacing: Theme.spacingXS
        model: root.sorted

        delegate: Rectangle {
            id: row
            required property var modelData
            readonly property bool inUse: modelData.containers > 0
            width: list.width
            height: 52
            radius: Theme.cornerRadiusL
            color: Theme.surfaceContainerHigh

            Column {
                anchors.left: parent.left
                anchors.leftMargin: Theme.spacingM
                anchors.right: badge.left
                anchors.rightMargin: Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                StyledText {
                    width: parent.width
                    elide: Text.ElideMiddle
                    text: row.modelData.dangling ? "<none>" : row.modelData.ref
                    font.pixelSize: Theme.fontSizeMedium
                    color: row.modelData.dangling ? Theme.surfaceVariantText : Theme.surfaceText
                }
                StyledText {
                    width: parent.width
                    elide: Text.ElideRight
                    text: row.modelData.id + " · " + row.modelData.created + " · " + D.formatSize(row.modelData.size)
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                }
            }

            Rectangle {
                id: badge
                anchors.right: del.left
                anchors.rightMargin: Theme.spacingXS
                anchors.verticalCenter: parent.verticalCenter
                visible: row.inUse || row.modelData.dangling
                width: visible ? badgeText.implicitWidth + 2 * Theme.spacingS : 0
                height: 22
                radius: 11
                color: row.inUse ? Theme.primaryContainer : Theme.surfaceContainerHighest
                StyledText {
                    id: badgeText
                    anchors.centerIn: parent
                    text: row.inUse ? "in use" : "dangling"
                    font.pixelSize: Theme.fontSizeSmall
                    color: row.inUse ? Theme.onPrimaryContainer : Theme.surfaceVariantText
                }
            }

            DActionButton {
                id: del
                anchors.right: parent.right
                anchors.rightMargin: Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
                enabled: !row.inUse && !root.docker.busy
                opacity: enabled ? 1 : 0.3
                iconName: "delete"
                iconColor: Theme.error
                tooltipText: row.inUse ? "Used by a container" : "Remove"
                onClicked: root.ctrl.ask("Remove " + (row.modelData.dangling ? row.modelData.id : row.modelData.ref) + "?",
                    "Frees about " + D.formatSize(row.modelData.unique) + ".",
                    "Remove", ["rmi", row.modelData.dangling ? row.modelData.id : row.modelData.ref], "Removing image")
            }
        }
    }
}
