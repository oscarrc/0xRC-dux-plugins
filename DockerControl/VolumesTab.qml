import QtQuick
import qs.Common
import qs.DCommon.Widgets
import "docker.js" as D

Item {
    id: root

    property var docker
    property var ctrl

    readonly property var sorted: docker.volumes.slice().sort((a, b) => b.size - a.size)

    function label(v) {
        return v.anonymous ? "anonymous " + v.name.slice(0, 12) : v.name;
    }

    Item {
        id: head
        width: parent.width
        height: 36

        StyledText {
            anchors.left: parent.left
            anchors.leftMargin: Theme.spacingXS
            anchors.verticalCenter: parent.verticalCenter
            text: root.docker.volumes.length + " volumes · " + D.formatSize(D.sum(root.docker.volumes))
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
            color: Theme.surfaceText
        }

        DButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            variant: "tonal"
            danger: true
            iconName: "delete_sweep"
            text: "Prune unused (" + D.formatSize(D.sum(root.docker.unusedVolumes)) + ")"
            enabled: root.docker.unusedVolumes.length > 0 && !root.docker.busy
            onClicked: root.ctrl.ask("Delete " + root.docker.unusedVolumes.length + " unused volumes?",
                root.docker.unusedVolumes.map(v => root.label(v)).join(", ")
                    + "\n\nNo container uses these, named ones included. Their data is gone for good ("
                    + D.formatSize(D.sum(root.docker.unusedVolumes)) + ").",
                "Delete data", ["volume", "prune", "-a", "-f"], "Pruning volumes")
        }
    }

    StyledText {
        anchors.centerIn: list
        visible: root.docker.loaded && root.docker.volumes.length === 0
        text: "No volumes"
        font.pixelSize: Theme.fontSizeMedium
        color: Theme.surfaceVariantText
    }

    ListView {
        id: list
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        clip: true
        spacing: Theme.spacingXS
        model: root.sorted

        delegate: Rectangle {
            id: row
            required property var modelData
            readonly property bool inUse: modelData.links > 0
            width: list.width
            height: 52
            radius: Theme.cornerRadiusL
            color: Theme.surfaceContainerHigh

            Column {
                anchors.left: parent.left
                anchors.leftMargin: Theme.spacingM
                anchors.right: del.left
                anchors.rightMargin: Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                StyledText {
                    width: parent.width
                    elide: Text.ElideMiddle
                    text: root.label(row.modelData)
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.surfaceText
                }
                StyledText {
                    width: parent.width
                    elide: Text.ElideRight
                    text: D.formatSize(row.modelData.size) + " · " + (row.modelData.users.length ? "used by " + row.modelData.users.join(", ") : row.inUse ? "in use" : "unused")
                    font.pixelSize: Theme.fontSizeSmall
                    color: row.inUse ? Theme.surfaceVariantText : Theme.warning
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
                tooltipText: row.inUse ? "Used by a container" : "Delete"
                onClicked: root.ctrl.ask("Delete volume " + root.label(row.modelData) + "?",
                    "Its data (" + D.formatSize(row.modelData.size) + ") is gone for good.",
                    "Delete data", ["volume", "rm", row.modelData.name], "Deleting volume")
            }
        }
    }
}
