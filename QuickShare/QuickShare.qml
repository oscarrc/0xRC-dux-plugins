import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Modals.FileBrowser
import qs.Modules.Plugins

PluginComponent {
    id: root

    popoutWidth: 420
    popoutHeight: 540

    // Mirrors of the helper's state, fed by its JSON events.
    property bool online: false
    property bool visibleNow: false
    property string deviceName: ""
    property var devices: ({})
    property var transfers: ({})
    // Files dropped on the pill, waiting for a device to be picked.
    property var pendingFiles: []
    property string pickerDevice: ""

    readonly property bool wantVisible: pluginData.visible ?? true
    readonly property bool wantSearch: pluginData.search ?? true
    readonly property var deviceList: Object.values(devices).sort((a, b) => a.name.localeCompare(b.name))
    readonly property var transferList: Object.values(transfers).sort((a, b) => Number(b.id) - Number(a.id))
    readonly property var active: transferList.filter(t => ["connecting", "asking", "waiting", "receiving", "sending"].includes(t.state))
    readonly property bool asking: active.some(t => t.state === "asking")
    readonly property var moving: active.filter(t => t.state === "receiving" || t.state === "sending")
    readonly property color pillColor: !online ? Theme.error : asking ? Theme.warning : moving.length ? Theme.primary : visibleNow ? root.pillIconColor : Theme.surfaceVariantText

    function send(c) {
        if (helper.running)
            helper.write(JSON.stringify(c) + "\n");
    }

    function configure() {
        send({ cmd: "config", visible: wantVisible, search: wantSearch, name: (pluginData.deviceName || "").trim(), downloads: (pluginData.downloads || "").trim() });
    }

    function setVisible(on) {
        pluginService.savePluginData(pluginId, "visible", on);
    }

    function sendFiles(deviceId, paths) {
        if (paths.length)
            send({ cmd: "send", device: deviceId, files: paths });
    }

    function handle(ev) {
        switch (ev.event) {
        case "state":
            visibleNow = ev.visible;
            deviceName = ev.name;
            break;
        case "device":
            devices[ev.id] = ev;
            devices = Object.assign({}, devices);
            break;
        case "device_lost":
            delete devices[ev.id];
            devices = Object.assign({}, devices);
            break;
        case "transfer":
            transfers[ev.id] = ev;
            transfers = Object.assign({}, transfers);
            break;
        case "transfer_removed":
            delete transfers[ev.id];
            transfers = Object.assign({}, transfers);
            break;
        case "error":
            console.warn("quickShare:", ev.error);
            break;
        }
    }

    onWantVisibleChanged: configure()
    onPluginDataChanged: configure()
    onInteractionActiveChanged: send({ cmd: "scan", on: interactionActive })

    // One helper per bar widget; they all share one daemon, which advertises this computer.
    Process {
        id: helper
        command: ["python3", "-I", Qt.resolvedUrl("quickshare.py").toString().replace("file://", ""), "client"]
        running: true
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => {
                try {
                    root.handle(JSON.parse(line));
                } catch (e) {
                    console.warn("quickShare: bad line", line);
                }
            }
        }
        onStarted: {
            root.online = true;
            root.configure();
            root.send({ cmd: "scan", on: root.interactionActive });
        }
        onExited: {
            root.online = false;
            // The daemon resends everything it still knows on reconnect.
            root.devices = {};
            root.transfers = {};
            restart.start();
        }
    }

    Timer {
        id: restart
        interval: 3000
        onTriggered: helper.running = true
    }

    pillClickAction: null
    pillDropAction: drop => {
        const paths = (drop.urls || []).map(u => decodeURIComponent(u.toString().replace("file://", ""))).filter(p => p.startsWith("/"));
        if (!paths.length)
            return;
        root.pendingFiles = paths;
        root.triggerPopout();
    }

    LazyLoader {
        id: pickerLoader
        active: false

        FileBrowserModal {
            browserTitle: "Choose files to share"
            bucket: "quickshare"
            multiple: true
            onAccepted: paths => {
                root.sendFiles(root.pickerDevice, paths);
                pickerLoader.active = false;
            }
            onDialogClosed: pickerLoader.active = false
        }
    }

    function pickFiles(deviceId) {
        pickerDevice = deviceId;
        closePopout();
        pickerLoader.active = true;
        pickerLoader.item.open();
    }

    function sizeText(bytes) {
        const units = ["B", "KB", "MB", "GB"];
        let i = 0;
        while (bytes >= 1000 && i < units.length - 1) {
            bytes /= 1000;
            i++;
        }
        return (i ? bytes.toFixed(1) : bytes) + " " + units[i];
    }

    function summary(t) {
        if (t.text)
            return t.text;
        if (t.files.length === 1)
            return t.files[0].name + " · " + sizeText(t.files[0].size);
        return t.files.length + " files · " + sizeText(t.files.reduce((s, f) => s + f.size, 0));
    }

    function stateText(t) {
        switch (t.state) {
        case "connecting":
            return "Connecting…";
        case "asking":
            return "Wants to share with you";
        case "waiting":
            return "Waiting for " + t.peer + " to accept";
        case "receiving":
        case "sending":
            return Math.round(t.progress * 100) + "%";
        case "done":
            return t.dir === "in" ? (t.text ? "Copied to clipboard" : "Saved to Downloads") : "Sent";
        case "rejected":
            return t.error || "Declined";
        case "cancelled":
            return t.error || "Cancelled";
        default:
            return t.error || "Failed";
        }
    }

    // Quick Share logo, tinted like the shell's own icons.
    component PillIcon: Image {
        property color tint: root.pillColor
        width: root.iconSize
        height: width
        sourceSize: Qt.size(width * 2, height * 2)
        source: Qt.resolvedUrl("icons/quickshare.svg")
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
            PillIcon {
                anchors.verticalCenter: parent.verticalCenter
            }
            StyledText {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.moving.length > 0
                text: root.moving.length ? Math.round(root.moving[0].progress * 100) + "%" : ""
                font.pixelSize: root.textSize
                color: root.pillTextColor
            }
        }
    }

    verticalBarPill: Component {
        Column {
            spacing: Theme.spacingXS
            PillIcon {
                anchors.horizontalCenter: parent.horizontalCenter
            }
            StyledText {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: root.moving.length > 0
                text: root.moving.length ? Math.round(root.moving[0].progress * 100) : ""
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
            Component.onDestruction: root.pendingFiles = []

            // Footer: device search switch, pinned to the bottom of the popout.
            Rectangle {
                id: footer
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 52
                radius: Theme.cornerRadius
                color: Theme.surfaceContainerHigh

                StyledText {
                    anchors.left: parent.left
                    anchors.leftMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Search nearby devices"
                    color: Theme.surfaceText
                }
                DToggle {
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.spacingM
                    anchors.verticalCenter: parent.verticalCenter
                    hideText: true
                    checked: root.wantSearch
                    onToggled: on => root.pluginService.savePluginData(root.pluginId, "search", on)
                }
            }

            Flickable {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: footer.top
                anchors.bottomMargin: Theme.spacingS
                contentHeight: col.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: col
                    width: parent.width
                    spacing: Theme.spacingM

                    // Header: name and visibility.
                    Item {
                        width: parent.width
                        height: 44

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Theme.spacingS
                            PillIcon {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Theme.iconSize
                                tint: Theme.primary
                            }
                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                StyledText {
                                    text: "Quick Share"
                                    font.pixelSize: Theme.fontSizeLarge + 4
                                    color: Theme.surfaceText
                                }
                                StyledText {
                                    text: !root.online ? "Service not running" : root.visibleNow ? "Visible to nearby devices as " + root.deviceName : "Hidden · you can still send"
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: root.online ? Theme.surfaceVariantText : Theme.error
                                }
                            }
                        }

                        DToggle {
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            hideText: true
                            checked: root.wantVisible
                            onToggled: on => root.setVisible(on)
                        }
                    }

                    // Files dropped on the pill.
                    Rectangle {
                        visible: root.pendingFiles.length > 0
                        width: parent.width
                        height: visible ? 40 : 0
                        radius: Theme.cornerRadius
                        color: Theme.primaryContainer
                        StyledText {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingM
                            anchors.right: clearPending.left
                            anchors.verticalCenter: parent.verticalCenter
                            elide: Text.ElideRight
                            text: "Pick a device for " + (root.pendingFiles.length === 1 ? root.pendingFiles[0].split("/").pop() : root.pendingFiles.length + " files")
                            color: Theme.onPrimaryContainer
                        }
                        DActionButton {
                            id: clearPending
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            iconName: "close"
                            iconColor: Theme.onPrimaryContainer
                            tooltipText: "Don't send"
                            onClicked: root.pendingFiles = []
                        }
                    }

                    // Transfers, newest first.
                    Repeater {
                        model: root.transferList

                        Rectangle {
                            id: card
                            required property var modelData
                            readonly property var t: modelData
                            readonly property bool live: ["connecting", "asking", "waiting", "receiving", "sending"].includes(t.state)
                            width: col.width
                            height: cardCol.implicitHeight + 2 * Theme.spacingM
                            radius: Theme.cornerRadius
                            color: t.state === "asking" ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh

                            Column {
                                id: cardCol
                                anchors.fill: parent
                                anchors.margins: Theme.spacingM
                                spacing: Theme.spacingS

                                Row {
                                    width: parent.width
                                    spacing: Theme.spacingS
                                    DIcon {
                                        anchors.verticalCenter: parent.verticalCenter
                                        name: card.t.dir === "in" ? "download" : "upload"
                                        size: Theme.iconSizeSmall + 4
                                        color: card.t.state === "failed" ? Theme.error : card.t.state === "done" ? Theme.success : Theme.primary
                                    }
                                    Column {
                                        width: parent.width - 2 * Theme.spacingS - Theme.iconSizeSmall - 4 - closeBtn.width
                                        StyledText {
                                            width: parent.width
                                            elide: Text.ElideRight
                                            text: (card.t.dir === "in" ? "From " : "To ") + (card.t.peer || "…") + (card.t.pin && card.live ? "  ·  PIN " + card.t.pin : "")
                                            font.weight: Theme.fontWeightMedium
                                            color: Theme.surfaceText
                                        }
                                        StyledText {
                                            width: parent.width
                                            elide: Text.ElideMiddle
                                            text: root.summary(card.t)
                                            font.pixelSize: Theme.fontSizeSmall
                                            color: Theme.surfaceVariantText
                                        }
                                        StyledText {
                                            width: parent.width
                                            elide: Text.ElideRight
                                            text: root.stateText(card.t)
                                            font.pixelSize: Theme.fontSizeSmall
                                            color: ["failed"].includes(card.t.state) ? Theme.error : card.t.state === "asking" ? Theme.warning : Theme.surfaceVariantText
                                        }
                                    }
                                    DActionButton {
                                        id: closeBtn
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: card.t.state !== "asking"
                                        iconName: "close"
                                        tooltipText: card.live ? "Cancel" : "Dismiss"
                                        onClicked: {
                                            if (card.live)
                                                return root.send({ cmd: "cancel", id: card.t.id });
                                            root.send({ cmd: "dismiss", id: card.t.id });
                                            delete root.transfers[card.t.id];
                                            root.transfers = Object.assign({}, root.transfers);
                                        }
                                    }
                                }

                                DLinearProgress {
                                    visible: card.t.state === "receiving" || card.t.state === "sending"
                                    width: parent.width
                                    value: card.t.progress
                                }

                                Row {
                                    anchors.right: parent.right
                                    spacing: Theme.spacingS
                                    visible: card.t.state === "asking" || (card.t.state === "done" && card.t.dir === "in")
                                    DButton {
                                        visible: card.t.state === "asking"
                                        text: "Decline"
                                        variant: "text"
                                        onClicked: root.send({ cmd: "reject", id: card.t.id })
                                    }
                                    DButton {
                                        visible: card.t.state === "asking"
                                        text: "Accept"
                                        onClicked: root.send({ cmd: "accept", id: card.t.id })
                                    }
                                    DButton {
                                        visible: card.t.state === "done" && card.t.dir === "in" && /^https?:\/\//.test(card.t.text || "")
                                        text: "Open link"
                                        variant: "tonal"
                                        onClicked: Quickshell.execDetached(["xdg-open", card.t.text])
                                    }
                                    DButton {
                                        visible: card.t.state === "done" && card.t.dir === "in" && card.t.paths.length > 0
                                        text: card.t.paths.length === 1 ? "Open" : "Show"
                                        variant: "tonal"
                                        onClicked: Quickshell.execDetached(["xdg-open", card.t.paths.length === 1 ? card.t.paths[0] : card.t.paths[0].replace(/\/[^/]*$/, "")])
                                    }
                                }
                            }
                        }
                    }

                    // Nearby devices; the search switch is in the footer.
                    Item {
                        width: parent.width
                        height: 28
                        StyledText {
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingS
                            anchors.bottom: parent.bottom
                            text: "Nearby devices"
                            font.pixelSize: Theme.fontSizeSmall
                            font.weight: Theme.fontWeightMedium
                            color: Theme.surfaceVariantText
                        }
                    }

                    StyledText {
                        visible: !root.wantSearch
                        width: parent.width
                        leftPadding: Theme.spacingS
                        rightPadding: Theme.spacingS
                        wrapMode: Text.WordWrap
                        text: "Search is off. Turn on Search nearby devices below to find devices to send to; receiving still works."
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }

                    StyledText {
                        visible: root.wantSearch && root.deviceList.length === 0
                        width: parent.width
                        leftPadding: Theme.spacingS
                        rightPadding: Theme.spacingS
                        wrapMode: Text.WordWrap
                        text: "Looking for devices… On Android, open Quick Share and set visibility to Everyone or Your devices, on the same Wi-Fi."
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }

                    Repeater {
                        model: root.wantSearch ? root.deviceList : []

                        Rectangle {
                            id: dev
                            required property var modelData
                            width: col.width
                            height: 52
                            radius: Theme.cornerRadius
                            color: devArea.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh

                            MouseArea {
                                id: devArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (root.pendingFiles.length) {
                                        root.sendFiles(dev.modelData.id, root.pendingFiles);
                                        root.pendingFiles = [];
                                    } else {
                                        root.pickFiles(dev.modelData.id);
                                    }
                                }
                            }

                            Row {
                                anchors.left: parent.left
                                anchors.leftMargin: Theme.spacingM
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Theme.spacingM
                                DIcon {
                                    anchors.verticalCenter: parent.verticalCenter
                                    name: ["devices", "smartphone", "tablet", "laptop"][dev.modelData.type] || "devices"
                                    size: Theme.iconSize
                                    color: Theme.primary
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    StyledText {
                                        text: dev.modelData.name
                                        color: Theme.surfaceText
                                    }
                                    StyledText {
                                        text: root.pendingFiles.length ? "Click to send" : "Click to choose files"
                                        font.pixelSize: Theme.fontSizeSmall
                                        color: Theme.surfaceVariantText
                                    }
                                }
                            }

                            DActionButton {
                                anchors.right: parent.right
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                iconName: "content_paste"
                                tooltipText: "Send clipboard text"
                                onClicked: {
                                    const text = Quickshell.clipboardText;
                                    if (text)
                                        root.send({ cmd: "send", device: dev.modelData.id, text: text });
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
