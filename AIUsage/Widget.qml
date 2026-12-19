import QtQuick
import QtQuick.Effects
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins

DesktopPluginComponent {
    id: root

    minWidth: 200
    // Each tile row needs room for at least its header and headline value.
    minHeight: 2 * gap + gridRows * 80 + (gridRows - 1) * gap

    property real backgroundOpacity: (pluginData.backgroundOpacity ?? 80) / 100
    property int refreshMinutes: pluginData.refreshMinutes ?? 5
    property var enabledProviders: [
        (pluginData.showClaude ?? true) ? "claude" : "",
        (pluginData.showCodex ?? true) ? "codex" : "",
        (pluginData.showOpencode ?? true) ? "opencode" : ""
    ].filter(p => p)
    property var providers: []
    property string lastError: ""
    // Monochrome brand logos, recoloured to the theme below.
    readonly property var logos: ({ "Claude": "claude.svg", "Codex": "codex.svg", "opencode": "opencode.svg" })
    readonly property real gap: Theme.spacingS
    readonly property int cols: width >= 2 * 200 ? 2 : 1
    readonly property int gridRows: Math.max(1, Math.ceil(providers.length / cols))

    onEnabledProvidersChanged: refresh()
    Component.onCompleted: refresh()

    function refresh() {
        if (fetcher.running || enabledProviders.length === 0)
            return;
        fetcher.command = ["python3", "-I", Qt.resolvedUrl("ai-usage.py").toString().replace("file://", "")].concat(enabledProviders);
        fetcher.running = true;
    }

    function levelColor(pct) {
        return pct >= 90 ? Theme.error : pct >= 75 ? Theme.warning : Theme.primary;
    }

    function untilText(epoch) {
        const s = epoch - Date.now() / 1000;
        if (!epoch || s <= 0) return "";
        const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
        return d ? d + "d " + h + "h" : h ? h + "h " + m + "m" : m + "m";
    }

    function agoText(epoch) {
        const m = Math.floor((Date.now() / 1000 - epoch) / 60);
        return m < 60 ? m + "m ago" : m < 1440 ? Math.floor(m / 60) + "h ago" : Math.floor(m / 1440) + "d ago";
    }

    function shortNum(n) {
        return n >= 1e9 ? (n / 1e9).toFixed(1) + "B" : n >= 1e6 ? (n / 1e6).toFixed(1) + "M" : n >= 1e3 ? (n / 1e3).toFixed(1) + "k" : String(n);
    }

    // Normalise each provider into: headline value, bar fraction (pct < 0 = no bar), right-hand note, small lines.
    function tileFor(p) {
        if (p.error)
            return { value: "—", pct: -1, note: "", lines: [{ text: p.error, color: p.error.startsWith("waiting") ? Theme.surfaceVariantText : Theme.error }] };
        if (p.stats) {
            const [today, week] = p.stats;
            return { value: shortNum(today.tokens), pct: -1, note: "tokens today", lines: [
                { text: "$" + today.cost.toFixed(2) + " today · 7d " + shortNum(week.tokens) + " · $" + week.cost.toFixed(2), color: Theme.surfaceVariantText }] };
        }
        const bars = p.bars ?? [];
        const week = bars.find(b => b.label === "Week") ?? bars[0];
        if (!week)
            return { value: "—", pct: -1, note: "", lines: [] };
        const lines = bars.filter(b => b !== week).map(b => ({
            text: b.label + " " + Math.round(b.pct) + "%" + (untilText(b.resets) ? " · resets " + untilText(b.resets) : ""),
            color: b.pct >= 75 ? levelColor(b.pct) : Theme.surfaceText }));
        if (p.asOf)
            lines.push({ text: "as of " + agoText(p.asOf), color: Theme.surfaceVariantText });
        return { value: Math.round(week.pct) + "%", pct: week.pct, note: untilText(week.resets), lines: lines };
    }

    Timer {
        interval: Math.max(1, root.refreshMinutes) * 60000
        running: true
        repeat: true
        onTriggered: root.refresh()
    }

    Process {
        id: fetcher
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.providers = JSON.parse(text).providers;
                    root.lastError = "";
                } catch (e) {
                    // Keep the last good data on screen; just flag the failure.
                    root.lastError = "update failed";
                }
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: Theme.cornerRadiusL
        color: Theme.hostSurface
        opacity: root.backgroundOpacity
    }

    MouseArea {
        anchors.fill: parent
        onClicked: root.refresh()
    }

    Grid {
        id: grid
        anchors.fill: parent
        anchors.margins: root.gap
        columns: root.cols
        spacing: root.gap

        Repeater {
            model: root.providers

            Rectangle {
                id: tile
                required property var modelData
                readonly property var info: root.tileFor(modelData)
                width: (grid.width - (root.cols - 1) * root.gap) / root.cols
                height: (grid.height - (root.gridRows - 1) * root.gap) / root.gridRows
                radius: Theme.cornerRadiusL
                color: Theme.surfaceContainer
                clip: true

                Column {
                    id: body
                    anchors.fill: parent
                    anchors.margins: Theme.spacingM
                    anchors.topMargin: Theme.spacingS + Theme.spacingXS
                    anchors.bottomMargin: Theme.spacingS
                    spacing: Theme.spacingXXS

                    Row {
                        spacing: Theme.spacingS
                        Image {
                            readonly property string logo: root.logos[tile.modelData.name] ?? ""
                            anchors.verticalCenter: parent.verticalCenter
                            width: Theme.iconSizeSmall
                            height: width
                            sourceSize: Qt.size(width * 2, height * 2)
                            source: logo ? Qt.resolvedUrl("icons/" + logo) : ""
                            layer.enabled: true
                            layer.effect: MultiEffect {
                                colorization: 1
                                colorizationColor: Theme.primary
                                brightness: 1
                            }
                        }
                        StyledText {
                            anchors.verticalCenter: parent.verticalCenter
                            text: tile.modelData.name
                            font.pixelSize: Theme.fontSizeMedium
                            font.weight: Theme.fontWeightMedium
                            color: Theme.surfaceText
                        }
                        StyledText {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: text !== ""
                            text: tile.modelData.plan ?? ""
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                    }

                    Item {
                        width: body.width
                        height: bigValue.implicitHeight
                        StyledText {
                            id: bigValue
                            text: tile.info.value
                            font.pixelSize: Theme.fontSizeXXLarge
                            font.weight: Theme.fontWeightMedium
                            color: Theme.surfaceText
                        }
                        StyledText {
                            anchors.right: parent.right
                            anchors.baseline: bigValue.baseline
                            text: tile.info.note
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                    }

                    Rectangle {
                        visible: tile.info.pct >= 0
                        width: body.width
                        height: 4
                        radius: 2
                        color: Theme.surfaceContainerHigh
                        Rectangle {
                            width: parent.width * Math.min(100, Math.max(0, tile.info.pct)) / 100
                            height: parent.height
                            radius: parent.radius
                            color: root.levelColor(tile.info.pct)
                            Behavior on width { NumberAnimation { duration: 300 } }
                        }
                    }

                    Item { width: 1; height: Theme.spacingXXS }

                    Repeater {
                        model: tile.info.lines
                        StyledText {
                            required property var modelData
                            width: body.width
                            elide: Text.ElideRight
                            text: modelData.text
                            font.pixelSize: Theme.fontSizeSmall
                            color: modelData.color
                        }
                    }
                }
            }
        }
    }

    StyledText {
        anchors.centerIn: parent
        visible: root.providers.length === 0
        text: root.lastError || "Loading…"
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
    }
}
