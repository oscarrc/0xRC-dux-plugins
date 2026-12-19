import QtQuick
import qs.Common
import qs.DCommon.Widgets

Item {
    id: root

    property var docker
    property var ctrl

    // Compose projects first (alphabetical), loose containers last; each group sorted by name.
    readonly property var groups: {
        const byProject = {};
        for (const c of docker.containers)
            (byProject[c.project] = byProject[c.project] || []).push(c);
        return Object.keys(byProject).sort((a, b) => (a === "") - (b === "") || a.localeCompare(b))
            .map(p => ({ project: p, items: byProject[p].sort((a, b) => a.name.localeCompare(b.name)) }));
    }

    function stateColor(c) {
        if (c.state === "restarting" || c.state === "paused" || c.health === "unhealthy")
            return Theme.warning;
        return c.running ? Theme.success : Theme.outlineVariant;
    }

    Item {
        id: head
        width: parent.width
        height: 36

        StyledText {
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.leftMargin: Theme.spacingXS
            text: root.docker.containers.length + " containers"
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
            color: Theme.surfaceText
        }

        DButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            variant: "tonal"
            iconName: "delete_sweep"
            text: "Remove stopped (" + root.docker.stoppedContainers.length + ")"
            enabled: root.docker.stoppedContainers.length > 0 && !root.docker.busy
            onClicked: root.ctrl.ask("Remove " + root.docker.stoppedContainers.length + " stopped containers?",
                root.docker.stoppedContainers.map(c => c.name).join(", ") + "\n\nTheir volumes are kept.",
                "Remove", ["container", "prune", "-f"], "Removing stopped containers")
        }
    }

    StyledText {
        anchors.centerIn: flick
        visible: root.docker.loaded && root.docker.containers.length === 0
        text: "No containers"
        font.pixelSize: Theme.fontSizeMedium
        color: Theme.surfaceVariantText
    }

    Flickable {
        id: flick
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        clip: true
        contentHeight: groupsCol.implicitHeight

        Column {
            id: groupsCol
            width: flick.width
            spacing: Theme.spacingM

            Repeater {
                model: root.groups

                Column {
                    id: group
                    required property var modelData
                    width: groupsCol.width
                    spacing: Theme.spacingXS

                    StyledText {
                        leftPadding: Theme.spacingXS
                        text: group.modelData.project || "Standalone"
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: Theme.fontWeightMedium
                        color: Theme.primary
                    }

                    Repeater {
                        model: group.modelData.items

                        Rectangle {
                            id: row
                            required property var modelData
                            readonly property bool focused: root.ctrl.focusName === modelData.name
                            width: groupsCol.width
                            height: 56
                            radius: Theme.cornerRadiusL
                            color: focused ? Theme.primaryContainer : Theme.surfaceContainerHigh
                            Component.onCompleted: if (focused) flick.contentY = Math.max(0, Math.min(mapToItem(groupsCol, 0, 0).y - Theme.spacingS, flick.contentHeight - flick.height))

                            Rectangle {
                                id: dot
                                anchors.left: parent.left
                                anchors.leftMargin: Theme.spacingM
                                anchors.verticalCenter: parent.verticalCenter
                                width: 8
                                height: 8
                                radius: 4
                                color: root.stateColor(row.modelData)
                            }

                            Column {
                                anchors.left: dot.right
                                anchors.leftMargin: Theme.spacingM
                                anchors.right: actions.left
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2
                                StyledText {
                                    width: parent.width
                                    elide: Text.ElideRight
                                    text: row.modelData.name
                                    font.pixelSize: Theme.fontSizeMedium
                                    color: row.focused ? Theme.onPrimaryContainer : Theme.surfaceText
                                }
                                StyledText {
                                    width: parent.width
                                    elide: Text.ElideRight
                                    text: [row.modelData.status, row.modelData.image, row.modelData.ports].filter(s => s).join(" · ")
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceVariantText
                                }
                            }

                            Row {
                                id: actions
                                anchors.right: parent.right
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 0
                                enabled: !root.docker.busy

                                DActionButton {
                                    iconName: row.modelData.running ? "stop" : "play_arrow"
                                    tooltipText: row.modelData.running ? "Stop" : "Start"
                                    onClicked: root.docker.run([row.modelData.running ? "stop" : "start", row.modelData.id],
                                        (row.modelData.running ? "Stopping " : "Starting ") + row.modelData.name)
                                }
                                DActionButton {
                                    visible: row.modelData.running
                                    iconName: "restart_alt"
                                    tooltipText: "Restart"
                                    onClicked: root.docker.run(["restart", row.modelData.id], "Restarting " + row.modelData.name)
                                }
                                DActionButton {
                                    iconName: "article"
                                    tooltipText: "Logs"
                                    onClicked: root.docker.openTerminal(["logs", "-f", "--tail", "200", row.modelData.name])
                                }
                                DActionButton {
                                    visible: row.modelData.running
                                    iconName: "terminal"
                                    tooltipText: "Shell"
                                    onClicked: root.docker.openTerminal(["exec", "-it", row.modelData.name, "sh", "-c", "command -v bash >/dev/null && exec bash || exec sh"])
                                }
                                DActionButton {
                                    visible: !row.modelData.running
                                    iconName: "delete"
                                    iconColor: Theme.error
                                    tooltipText: "Remove"
                                    onClicked: root.ctrl.ask("Remove " + row.modelData.name + "?",
                                        "The container is deleted. Named volumes it used are kept.",
                                        "Remove", ["rm", row.modelData.id], "Removing " + row.modelData.name)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
