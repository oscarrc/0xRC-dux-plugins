import QtQuick
import QtQuick.Effects
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    popoutWidth: 480
    popoutHeight: 600

    readonly property color pillColor: !dockerSvc.available ? Theme.error : dockerSvc.warn ? Theme.warning : root.pillIconColor
    // Container to highlight when jumping from Overview to Containers.
    property string focusName: ""
    property int tab: 0
    // { title, body, action, args, label } while a destructive action waits for confirmation
    property var pending: null

    function ask(title, body, action, args, label) {
        pending = { title: title, body: body, action: action, args: args, label: label };
    }

    DockerData {
        id: dockerSvc
        binary: root.pluginData.dockerBinary || "docker"
        terminal: root.pluginData.terminal || ""
        statsActive: root.interactionActive && root.tab === 0
    }

    component Logo: Image {
        property color tint: root.pillColor
        width: root.iconSize
        height: width
        sourceSize: Qt.size(width * 2, height * 2)
        source: Qt.resolvedUrl("icons/docker.svg")
        layer.enabled: true
        layer.effect: MultiEffect {
            colorization: 1
            colorizationColor: tint
            brightness: 1
        }
    }

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS
            Logo {
                anchors.verticalCenter: parent.verticalCenter
            }
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                visible: dockerSvc.available
                text: dockerSvc.running.length
                font.pixelSize: root.textSize
                color: root.pillTextColor
            }
        }
    }

    verticalBarPill: Component {
        Column {
            spacing: Theme.spacingXS
            Logo {
                anchors.horizontalCenter: parent.horizontalCenter
            }
            StyledText {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: dockerSvc.available
                text: dockerSvc.running.length
                font.pixelSize: root.textSize
                color: root.pillTextColor
            }
        }
    }

    popoutContent: Component {
        Item {
            id: pop
            implicitWidth: root.popoutWidth
            implicitHeight: root.popoutHeight

            // Set by the popout host; every open starts on Overview with fresh data.
            property var parentPopout: null
            Connections {
                target: pop.parentPopout
                function onOpened() {
                    root.tab = 0;
                    root.focusName = "";
                    dockerSvc.refresh();
                }
            }
            Component.onCompleted: dockerSvc.refresh()
            Component.onDestruction: root.pending = null

            Column {
                id: top
                width: parent.width
                spacing: Theme.spacingS

                Item {
                    width: parent.width
                    height: 40

                    Row {
                        anchors.left: parent.left
                        anchors.leftMargin: Theme.spacingS
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.spacingS
                        Logo {
                            width: Theme.iconSize
                            tint: Theme.primary
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        StyledText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Docker"
                            font.pixelSize: Theme.fontSizeLarge + 4
                            color: Theme.surfaceText
                        }
                        StyledText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: !dockerSvc.available ? dockerSvc.errorText : dockerSvc.running.length + " running · " + dockerSvc.containers.length + " total"
                            font.pixelSize: Theme.fontSizeSmall
                            color: dockerSvc.available ? Theme.surfaceVariantText : Theme.error
                        }
                    }

                    DActionButton {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        iconName: "refresh"
                        tooltipText: "Refresh"
                        onClicked: dockerSvc.refresh()
                    }
                }

                DTabBar {
                    width: parent.width
                    model: [
                        { text: "Overview", icon: "dashboard" },
                        { text: "Containers", icon: "deployed_code" },
                        { text: "Images", icon: "layers" },
                        { text: "Volumes", icon: "hard_drive" }
                    ]
                    currentIndex: root.tab
                    onTabClicked: index => root.tab = index
                }
            }

            Item {
                anchors.top: top.bottom
                anchors.topMargin: Theme.spacingS
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom

                OverviewTab {
                    anchors.fill: parent
                    visible: root.tab === 0
                    docker: dockerSvc
                    onOpenContainer: name => {
                        root.focusName = name;
                        root.tab = 1;
                    }
                }
                ContainersTab {
                    anchors.fill: parent
                    visible: root.tab === 1
                    docker: dockerSvc
                    ctrl: root
                }
                ImagesTab {
                    anchors.fill: parent
                    visible: root.tab === 2
                    docker: dockerSvc
                    ctrl: root
                }
                VolumesTab {
                    anchors.fill: parent
                    visible: root.tab === 3
                    docker: dockerSvc
                    ctrl: root
                }
            }

            // Confirmation for remove/prune. Covers the popout so nothing else can be clicked meanwhile.
            Rectangle {
                anchors.fill: parent
                visible: root.pending !== null
                color: Qt.rgba(0, 0, 0, 0.45)
                radius: Theme.cornerRadius

                MouseArea {
                    anchors.fill: parent
                    onClicked: root.pending = null
                }

                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width - 2 * Theme.spacingL
                    height: confirmCol.implicitHeight + 2 * Theme.spacingL
                    radius: Theme.cornerRadiusL
                    color: Theme.surfaceContainerHigh

                    MouseArea {
                        anchors.fill: parent
                    }

                    Column {
                        id: confirmCol
                        anchors.fill: parent
                        anchors.margins: Theme.spacingL
                        spacing: Theme.spacingM

                        StyledText {
                            width: parent.width
                            text: root.pending?.title ?? ""
                            font.pixelSize: Theme.fontSizeLarge
                            font.weight: Theme.fontWeightMedium
                            color: Theme.surfaceText
                            wrapMode: Text.WordWrap
                        }
                        StyledText {
                            width: parent.width
                            text: root.pending?.body ?? ""
                            font.pixelSize: Theme.fontSizeMedium
                            color: Theme.surfaceVariantText
                            wrapMode: Text.WordWrap
                        }
                        Row {
                            anchors.right: parent.right
                            spacing: Theme.spacingS
                            DButton {
                                text: "Cancel"
                                variant: "text"
                                onClicked: root.pending = null
                            }
                            DButton {
                                text: root.pending?.action ?? "Delete"
                                danger: true
                                onClicked: {
                                    dockerSvc.run(root.pending.args, root.pending.label);
                                    root.pending = null;
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
