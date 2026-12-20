import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Services

// Chat with an AI from the launcher: type the trigger ($) and a message, Enter sends it and the
// reply streams into a conversation card in the results. Enter while it answers stops it.
Item {
    id: root

    property var pluginService: null
    property string trigger: "$"
    signal itemsChanged

    readonly property string pluginId: "searchAssistant"
    readonly property string helper: decodeURIComponent(Qt.resolvedUrl("ask.py").toString().replace("file://", ""))
    // Re-read on every keystroke under the trigger, so settings changes apply right away.
    property string provider: "lmstudio"
    property string modelSetting: ""
    property string effortSetting: ""
    readonly property var providerNames: ({
            "lmstudio": "the loaded model",
            "claude": "Claude Code",
            "codex": "Codex",
            "opencode": "opencode"
        })

    property string query: ""          // what's typed after the trigger
    // The conversation so far: {role: "user" | "assistant" | "error", text}. Reassigned, never
    // mutated, and only when a message ends; the reply being written lives in `answer`.
    property var messages: []
    property string answer: ""
    property string thinking: ""       // the model's reasoning, shown one line at a time
    property var session: ({})         // {provider, id}: the CLI conversation to resume
    property string model: ""
    property string state_: "idle"     // idle, working, thinking, streaming
    property string status: ""
    readonly property bool running: asker.running
    property var controller: null      // the launcher's, handed over by the card

    // The provider/model picker at the bottom of the card.
    readonly property var providers: [
        {
            "id": "lmstudio",
            "name": "LM Studio"
        },
        {
            "id": "openai",
            "name": "OpenAI-compatible"
        },
        {
            "id": "anthropic",
            "name": "Anthropic-compatible"
        },
        {
            "id": "claude",
            "name": "Claude Code"
        },
        {
            "id": "codex",
            "name": "Codex"
        },
        {
            "id": "opencode",
            "name": "opencode"
        }
    ]
    property string picker: ""         // "", "provider" or "model": which list is open
    property var models: []            // [{id, name, efforts}] for modelsFor
    property var defaultEfforts: []    // the provider's default model's
    property string modelsFor: ""
    property string modelsError: ""
    readonly property bool loadingModels: modelLister.running

    // Only the CLIs that take a reasoning effort get the effort picker.
    readonly property bool hasEffort: provider === "claude" || provider === "codex"
    readonly property var efforts: {
        if (modelsFor !== provider)
            return [];
        const m = models.find(m => m.id === modelSetting);
        return m ? (m.efforts || []) : defaultEfforts;
    }

    function providerName(id) {
        return (providers.find(p => p.id === id) || {}).name || id;
    }

    function togglePicker(which) {
        picker = picker === which ? "" : which;
        if ((picker === "model" || picker === "effort") && modelsFor !== provider && !modelLister.running) {
            models = [];
            modelsError = "";
            modelLister.environment = configEnv(provider);
            modelLister.forProvider = provider;
            modelLister.running = true;
        }
    }

    function choose(value) {
        if (picker === "provider" && value !== provider) {
            pluginService.savePluginData(pluginId, "provider", value);
            pluginService.savePluginData(pluginId, "model", "");  // models and efforts differ per provider
            pluginService.savePluginData(pluginId, "effort", "");
            provider = value;
            modelSetting = "";
            effortSetting = "";
        } else if (picker === "model") {
            pluginService.savePluginData(pluginId, "model", value);
            modelSetting = value;
            if (effortSetting && !efforts.includes(effortSetting)) {  // the new model doesn't offer it
                pluginService.savePluginData(pluginId, "effort", "");
                effortSetting = "";
            }
        } else if (picker === "effort") {
            pluginService.savePluginData(pluginId, "effort", value);
            effortSetting = value;
        }
        picker = "";
    }

    function configEnv(prov) {
        return {
            "SA_PROVIDER": prov,
            "SA_BASE_URL": setting("baseUrl", ""),
            "SA_API_KEY": setting("apiKey", ""),  // via the environment, not argv: argv shows in ps
            "SA_MODEL": setting("model", ""),
            "SA_THINKING": String(setting("thinking", false)),
            "SA_EFFORT": prov === "claude" || prov === "codex" ? setting("effort", "") : ""
        };
    }

    // Live section: the launcher shows these cards under our trigger and asks again on every keystroke.
    readonly property string sectionTitle: "Search Assistant"
    readonly property string sectionIcon: "smart_toy"
    readonly property Component sectionCard: chatCard

    // Live sections (our card) only render in the launcher's All mode. In the others, which the
    // launcher remembers once picked, offer a row that switches to All and asks again.
    function getItems(query) {
        if (SessionData.launcherLastMode === "all")
            return [];
        return [{
                name: "Show answers in All",
                comment: "Search Assistant answers appear in the launcher's All mode",
                icon: "material:smart_toy",
                action: "all",
                _preScored: 1000,  // always listed, whatever the question
                fullQuery: triggerText() + query
            }];
    }

    function getSectionItems(fullQuery) {
        const trig = triggerText();
        if (!trig || !fullQuery.startsWith(trig))
            return [];
        query = fullQuery.slice(trig.length).trim();
        provider = setting("provider", "lmstudio");
        modelSetting = setting("model", "");
        effortSetting = setting("effort", "");
        return [{
                id: "chat",
                name: "Search Assistant",
                comment: query,
                icon: "material:smart_toy",
                action: "send",
                keepOpen: true,
                preferSelect: true
            }];
    }

    function executeItem(item) {
        if (item.action === "all") {
            SessionData.setLauncherLastMode("all");
            // The launcher closes after this row; reopen it once it has.
            Quickshell.execDetached(["sh", "-c", 'sleep 0.4; exec dms ipc call spotlight openQuery "$1"', "sh", item.fullQuery]);
            return;
        }
        if (running)
            stop();
        else if (query)
            send(query);
    }

    function triggerText() {
        return PluginService.getPluginTrigger(pluginId) || trigger;
    }

    function setting(key, fallback) {
        return pluginService ? pluginService.loadPluginData(pluginId, key, fallback) : fallback;
    }

    function addMessage(role, text) {
        messages = messages.concat([{
                role: role,
                text: text
            }]);
    }

    function send(text) {
        addMessage("user", text);
        answer = "";
        thinking = "";
        model = "";
        status = "Enter to stop";
        state_ = "working";
        const prov = setting("provider", "lmstudio");
        picker = "";
        asker.environment = configEnv(prov);
        asker.command = ["python3", "-I", helper];
        asker.request = JSON.stringify({
            "messages": messages.filter(m => m.role !== "error").map(m => ({
                        "role": m.role,
                        "content": m.text
                    })),
            // A session only means something to the CLI that started it.
            "session": session.provider === prov ? session.id : ""
        }) + "\n";
        asker.running = true;
        // Ready for the follow-up: the search field goes back to just the trigger.
        if (controller)
            controller.searchQueryRequested(triggerText());
    }

    // Keeps what was written so far as the reply.
    function finish(error) {
        if (answer)
            addMessage("assistant", answer);
        if (error)
            addMessage("error", error);
        answer = "";
        thinking = "";
        state_ = "idle";
    }

    function stop() {
        asker.running = false;
        finish("");
    }

    function newChat() {
        if (running)
            asker.running = false;
        messages = [];
        session = {};
        answer = "";
        thinking = "";
        state_ = "idle";
    }

    // [{code, lang, text}]; an unclosed fence (still streaming) runs to the end.
    function splitBlocks(text) {
        const out = [];
        let cur = {
            code: false,
            lang: "",
            lines: []
        };
        for (const line of text.split("\n")) {
            const fence = line.match(/^\s*(```|~~~)\s*([^\s`]*)/);
            if (fence) {
                if (cur.code || cur.lines.length)
                    out.push(cur);
                cur = cur.code ? {
                    code: false,
                    lang: "",
                    lines: []
                } : {
                    code: true,
                    lang: fence[2],
                    lines: []
                };
            } else {
                cur.lines.push(line);
            }
        }
        if (cur.code || cur.lines.join("").trim())
            out.push(cur);
        return out.map(b => ({
                    code: b.code,
                    lang: b.lang,
                    text: b.lines.join("\n").replace(/^\n+|\s+$/g, "")
                })).filter(b => b.code || b.text);
    }

    function copy(text, what) {
        Quickshell.execDetached(["dms", "cl", "copy", text]);
        ToastService.showInfo("Search Assistant", what + " copied");
    }

    Process {
        id: asker
        property string request: ""
        stdinEnabled: true
        onStarted: write(request)
        stdout: SplitParser {
            onRead: line => {
                if (root.state_ === "idle")  // stopped: drop what was still on its way
                    return;
                let ev;
                try {
                    ev = JSON.parse(line);
                } catch (e) {
                    return;
                }
                if (ev.status) {
                    root.status = ev.status;
                } else if (ev.model) {
                    root.model = ev.model;
                } else if (ev.session) {
                    root.session = {
                        "provider": asker.environment.SA_PROVIDER,
                        "id": ev.session
                    };
                } else if ("thinking" in ev) {  // Claude Code's is empty: only "Thinking…" shows
                    root.thinking += ev.thinking;
                    // Trimmed rarely and in one go: trimming every time would re-wrap the visible line constantly.
                    if (root.thinking.length > 8000)
                        root.thinking = root.thinking.slice(-4000);
                    if (root.state_ !== "streaming")
                        root.state_ = "thinking";
                } else if (ev.delta) {
                    root.answer += ev.delta;
                    root.state_ = "streaming";
                } else if (ev.done) {
                    root.finish("");
                } else if (ev.error) {
                    root.finish(ev.error);
                }
            }
        }
        onExited: code => {
            if (root.state_ !== "idle")
                root.finish(root.answer ? "" : "The assistant stopped answering (exit " + code + ")");
        }
    }

    Process {
        id: modelLister
        property string forProvider: ""
        command: ["python3", "-I", root.helper, "--models"]
        stdout: SplitParser {
            onRead: line => {
                let ev;
                try {
                    ev = JSON.parse(line);
                } catch (e) {
                    return;
                }
                if (ev.models) {
                    root.models = ev.models;
                    root.defaultEfforts = ev.efforts || [];
                    root.modelsFor = modelLister.forProvider;
                } else if (ev.error) {
                    root.modelsError = ev.error;
                }
            }
        }
    }

    // A small pill button: label and a chevron.
    component PickerChip: Item {
        id: chip
        property string label
        property bool open: false
        property bool chevron: true       // the pickers have one; the choices in a list don't
        signal clicked
        implicitWidth: chipRow.implicitWidth + Theme.spacingM * 2
        implicitHeight: chipRow.implicitHeight + Theme.spacingXS * 2

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: chip.open || chipArea.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh
        }

        Row {
            id: chipRow
            anchors.centerIn: parent
            spacing: Theme.spacingXS

            Text {
                text: chip.label
                color: Theme.surfaceText
                font.family: Theme.fontFamily
                font.pixelSize: Theme.fontSizeSmall
                anchors.verticalCenter: parent.verticalCenter
            }

            DIcon {
                visible: chip.chevron
                name: chip.open ? "expand_less" : "expand_more"
                size: Theme.fontSizeMedium
                color: Theme.surfaceVariantText
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        MouseArea {
            id: chipArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: chip.clicked()
        }
    }

    Component {
        id: chatCard

        Item {
            id: card

            property var launcherItem
            property bool selected
            property bool expanded
            property var controller
            onControllerChanged: if (controller)
                root.controller = controller

            readonly property real maxChatHeight: Math.round((Screen.height || 1080) * 0.55)
            readonly property bool hasChat: root.messages.length > 0 || root.running
            readonly property string hint: {
                if (root.running)
                    return root.state_ === "streaming" ? "Enter to stop" : root.state_ === "thinking" ? "Thinking…  ·  Enter to stop" : root.status;
                const who = root.modelSetting ? root.modelSetting.split("/").pop() : root.providerNames[root.provider] ?? "the assistant";
                if (!root.query)
                    return root.messages.length ? "Type a follow-up for " + who : "Type a question for " + who;
                return "Enter to send to " + who;
            }

            implicitHeight: column.implicitHeight + Theme.spacingS

            // The launcher paints one surface behind the whole row. Take its look for the
            // conversation card and clear it, so the pickers sit below the card on the launcher's
            // background. shortcut: matches the launcher's surface by shape (DMS 1.4 ResultsList);
            // if a DMS update changes it, the surface simply stays and the layout still works.
            property var surface: null
            readonly property color surfaceColor: Theme.foregroundColor(Theme.cardSurface, Theme.isFloatingWindow(card))
            // The launcher's selection ring would frame the pickers too; hidden while this card is
            // the selected one, and restored when the card goes away.
            property var ring: null
            Component.onDestruction: {
                if (ring)
                    ring.opacity = 1;
                if (surface) {
                    surface.color = Qt.binding(() => Theme.foregroundColor(Theme.cardSurface, Theme.isFloatingWindow(surface)));
                    surface.border.width = Qt.binding(() => Theme.layerOutlineWidth);
                }
            }
            function takeSurface() {
                const me = card.mapToItem(null, 0, 0);
                for (let a = card.parent; a; a = a.parent) {
                    const hl = a.highlightItem;
                    if (!ring && hl && hl.ring !== undefined) {
                        const id = root.pluginId;
                        hl.opacity = Qt.binding(() => hl.card && hl.card.cardItem && hl.card.cardItem.pluginId === id ? 0 : 1);
                        ring = hl;
                    }
                    for (const c of surface ? [] : a.children) {
                        if (c.z !== -1 || c.radius !== Theme.cornerRadiusXL || !c.border)
                            continue;
                        const p = c.mapToItem(null, 0, 0);
                        if (Math.abs(p.x - me.x) > 2 || Math.abs(p.y - me.y) > 2)
                            continue;
                        c.color = "transparent";
                        c.border.width = 0;
                        surface = c;
                        break;
                    }
                }
            }
            // Retried: the row may still be sliding in when the card is created.
            Timer {
                property int tries: 0
                interval: 100
                repeat: true
                running: !(card.surface && card.ring) && tries < 20
                triggeredOnStart: true
                onTriggered: {
                    tries++;
                    card.takeSurface();
                }
            }

            // Takes the pointer before the launcher's own hover/click layer under the card, so the
            // card doesn't light up on hover or send on a stray click (Enter still sends).
            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.AllButtons
            }

            Column {
                id: column
                anchors.fill: parent
                spacing: Theme.spacingS

                // The conversation (or the start prompt) is the card; the pickers sit below it.
                Rectangle {
                    width: parent.width
                    height: inner.implicitHeight + Theme.spacingM * 2
                    radius: Theme.cornerRadiusXL
                    color: card.surface ? card.surfaceColor : "transparent"
                    border.color: Theme.outlineMedium
                    border.width: card.surface ? Theme.layerOutlineWidth : 0

                    Column {
                        id: inner
                        x: Theme.spacingM
                        y: Theme.spacingM
                        width: parent.width - Theme.spacingM * 2
                        spacing: Theme.spacingS

                        Item {
                            width: parent.width
                            height: Math.max(Theme.iconSizeSmall, hintText.implicitHeight)

                            DIcon {
                                id: headerIcon
                                name: "smart_toy"
                                size: Theme.iconSizeSmall
                                color: Theme.primary
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                id: hintText
                                anchors.left: headerIcon.right
                                anchors.leftMargin: Theme.spacingS
                                anchors.right: newChatButton.left
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                text: card.hint
                                color: Theme.surfaceVariantText
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSizeSmall
                                elide: Text.ElideRight
                            }

                            // The MouseArea sits beside the Row, not in it: sized to the Row from inside, it re-laid the Row forever.
                            Item {
                                id: newChatButton
                                visible: card.hasChat
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                width: newChatRow.implicitWidth
                                height: newChatRow.implicitHeight

                            Row {
                                id: newChatRow
                                spacing: Theme.spacingXS

                                DIcon {
                                    name: "add_comment"
                                    size: Theme.fontSizeMedium
                                    color: newChatArea.containsMouse ? Theme.primary : Theme.surfaceVariantText
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    text: "New chat"
                                    color: newChatArea.containsMouse ? Theme.primary : Theme.surfaceVariantText
                                    font.family: Theme.fontFamily
                                    font.pixelSize: Theme.fontSizeSmall
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                            }

                                MouseArea {
                                    id: newChatArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.newChat()
                                }
                            }
                        }

                        Flickable {
                            id: flick
                            visible: card.hasChat
                            width: parent.width
                            height: Math.min(chat.implicitHeight, card.maxChatHeight)
                            contentWidth: width
                            contentHeight: chat.implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            // Sticks to the newest message until the user scrolls up.
                            property bool follow: true
                            onMovementEnded: follow = contentY >= contentHeight - height - 4
                            onContentHeightChanged: if (follow)
                                contentY = Math.max(0, contentHeight - height)

                            Column {
                                id: chat
                                width: flick.width
                                spacing: Theme.spacingM

                                Repeater {
                                    model: root.messages.length

                                    Loader {
                                        required property int index
                                        readonly property var msg: root.messages[index] ?? ({})
                                        width: chat.width
                                        sourceComponent: msg.role === "user" ? userBubble : msg.role === "error" ? errorLine : assistantReply
                                        onLoaded: item.text = Qt.binding(() => msg.text ?? "")
                                    }
                                }

                                // Three pulsing dots under the question until the reply or its reasoning starts.
                                Row {
                                    visible: root.running && root.answer === "" && !(root.state_ === "thinking" && root.thinking !== "")
                                    leftPadding: Theme.spacingS
                                    topPadding: Theme.spacingXS
                                    bottomPadding: Theme.spacingXS
                                    spacing: 5

                                    Repeater {
                                        model: 3

                                        Rectangle {
                                            required property int index
                                            width: 7
                                            height: 7
                                            radius: 3.5
                                            color: Theme.surfaceVariantText
                                            opacity: 0.3

                                            SequentialAnimation on opacity {
                                                running: parent.visible
                                                loops: Animation.Infinite
                                                PauseAnimation {
                                                    duration: index * 160
                                                }
                                                NumberAnimation {
                                                    to: 1
                                                    duration: 320
                                                    easing.type: Easing.InOutSine
                                                }
                                                NumberAnimation {
                                                    to: 0.3
                                                    duration: 320
                                                    easing.type: Easing.InOutSine
                                                }
                                                PauseAnimation {
                                                    duration: (2 - index) * 160 + 200
                                                }
                                            }
                                        }
                                    }
                                }

                                // The reasoning as it streams, one line at a time: each new line slides up into view.
                                Row {
                                    visible: root.state_ === "thinking" && root.thinking !== ""
                                    width: chat.width
                                    spacing: Theme.spacingS

                                    DIcon {
                                        name: "lightbulb"
                                        size: Theme.fontSizeMedium
                                        color: Theme.primary
                                        anchors.verticalCenter: parent.verticalCenter

                                        SequentialAnimation on opacity {
                                            running: root.state_ === "thinking"
                                            loops: Animation.Infinite
                                            NumberAnimation {
                                                to: 0.35
                                                duration: 700
                                                easing.type: Easing.InOutSine
                                            }
                                            NumberAnimation {
                                                to: 1
                                                duration: 700
                                                easing.type: Easing.InOutSine
                                            }
                                        }
                                    }

                                    Item {
                                        width: parent.width - Theme.fontSizeMedium - Theme.spacingS
                                        height: Math.ceil(thinkMetrics.lineSpacing)
                                        clip: true

                                        FontMetrics {
                                            id: thinkMetrics
                                            font: thinkText.font
                                        }

                                        Text {
                                            id: thinkText
                                            width: parent.width
                                            // Bottom-aligned: only the newest line shows.
                                            y: Math.min(0, parent.height - contentHeight)
                                            text: root.thinking.replace(/\s+/g, " ").trim()
                                            textFormat: Text.PlainText
                                            wrapMode: Text.Wrap
                                            color: Theme.surfaceVariantText
                                            font.family: Theme.fontFamily
                                            font.pixelSize: Theme.fontSizeSmall
                                            font.italic: true

                                            Behavior on y {
                                                NumberAnimation {
                                                    duration: 200
                                                    easing.type: Easing.OutCubic
                                                }
                                            }
                                        }
                                    }
                                }

                                // The reply being written.
                                Loader {
                                    active: root.answer !== ""
                                    visible: active
                                    width: chat.width
                                    sourceComponent: assistantReply
                                    onLoaded: {
                                        item.text = Qt.binding(() => root.answer);
                                        item.live = true;
                                    }
                                }
                            }
                        }
                    }
                }

                // The open picker's choices.
                Rectangle {
                    visible: root.picker !== ""
                    width: parent.width
                    height: Math.min(choices.implicitHeight, 220) + Theme.spacingS * 2
                    radius: Theme.cornerRadius
                    color: card.surface ? card.surfaceColor : Theme.surfaceContainer

                    Flickable {
                        anchors.fill: parent
                        anchors.margins: Theme.spacingS
                        contentHeight: choices.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds

                        Flow {
                            id: choices
                            width: parent.width
                            spacing: Theme.spacingXS

                            readonly property var options: root.picker === "provider" ? root.providers : root.picker === "model" ? [
                                    {
                                        "id": "",
                                        "name": "Default"
                                    }
                                ].concat(root.modelsFor === root.provider ? root.models : []) : root.picker === "effort" ? [
                                    {
                                        "id": "",
                                        "name": "Default"
                                    }
                                ].concat(root.efforts.map(e => ({
                                            "id": e,
                                            "name": e
                                        }))) : []
                            readonly property string current: root.picker === "provider" ? root.provider : root.picker === "model" ? root.modelSetting : root.effortSetting

                            Text {
                                visible: (root.picker === "model" || root.picker === "effort") && (root.loadingModels || root.modelsError !== "")
                                text: root.loadingModels ? "Loading models…" : root.modelsError
                                color: root.modelsError && !root.loadingModels ? Theme.error : Theme.surfaceVariantText
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSizeSmall
                                width: choices.width
                                wrapMode: Text.Wrap
                            }

                            Repeater {
                                model: choices.options

                                PickerChip {
                                    required property var modelData
                                    label: (modelData.id === choices.current ? "✓ " : "") + modelData.name
                                    open: modelData.id === choices.current
                                    chevron: false
                                    onClicked: root.choose(modelData.id)
                                }
                            }
                        }
                    }
                }


                Item {
                    width: parent.width
                    height: pickers.implicitHeight

                    Row {
                        id: pickers
                        anchors.right: parent.right
                        spacing: Theme.spacingXS

                        PickerChip {
                            label: root.providerName(root.provider)
                            open: root.picker === "provider"
                            onClicked: root.togglePicker("provider")
                        }

                        PickerChip {
                            label: root.modelSetting ? root.modelSetting.split("/").pop() : "Default model"
                            open: root.picker === "model"
                            onClicked: root.togglePicker("model")
                        }

                        PickerChip {
                            visible: root.hasEffort
                            label: root.effortSetting ? root.effortSetting + " effort" : "Default effort"
                            open: root.picker === "effort"
                            onClicked: root.togglePicker("effort")
                        }
                    }
                }
            }

            Connections {
                target: root
                function onMessagesChanged() {
                    flick.follow = true;
                }
            }

            Component {
                id: userBubble

                Item {
                    id: userItem
                    property string text
                    implicitHeight: bubble.height

                    Rectangle {
                        id: bubble
                        anchors.right: parent.right
                        width: Math.min(bubbleText.implicitWidth, userItem.width * 0.8) + Theme.spacingM * 2
                        height: bubbleText.implicitHeight + Theme.spacingS * 2
                        radius: Theme.cornerRadius
                        color: Theme.primaryContainer

                        Text {
                            id: bubbleText
                            x: Theme.spacingM
                            y: Theme.spacingS
                            width: Math.min(implicitWidth, userItem.width * 0.8)
                            text: userItem.text
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            color: Theme.onPrimaryContainer
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSizeMedium
                        }
                    }
                }
            }

            Component {
                id: errorLine

                Row {
                    id: errorItem
                    property string text
                    spacing: Theme.spacingS

                    DIcon {
                        name: "error"
                        size: Theme.fontSizeMedium
                        color: Theme.error
                    }

                    Text {
                        width: errorItem.width - Theme.fontSizeMedium - Theme.spacingS
                        text: errorItem.text
                        color: Theme.error
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSizeSmall
                        wrapMode: Text.Wrap
                    }
                }
            }

            Component {
                id: assistantReply

                // Each reply in a full-width card of its own.
                Rectangle {
                    id: reply
                    property string text
                    property bool live: false
                    readonly property var blocks: root.splitBlocks(text)
                    implicitHeight: replyColumn.implicitHeight + Theme.spacingM * 2
                    radius: Theme.cornerRadius
                    color: Theme.surfaceContainerHigh

                    Column {
                        id: replyColumn
                        anchors.fill: parent
                        anchors.margins: Theme.spacingM
                        spacing: Theme.spacingS

                        Repeater {
                            // A count, not the array: delegates stay put while the reply grows.
                            model: reply.blocks.length

                            Loader {
                                required property int index
                                readonly property var block: reply.blocks[index] ?? ({})
                                width: replyColumn.width
                                sourceComponent: block.code ? codeBlock : textBlock
                                onLoaded: item.block = Qt.binding(() => block)
                            }
                        }

                        // The MouseArea sits beside the Row, not in it (see New chat).
                        Item {
                            visible: !reply.live
                            width: copyRow.implicitWidth
                            height: copyRow.implicitHeight

                            Row {
                                id: copyRow
                                spacing: Theme.spacingXS

                                DIcon {
                                    name: "content_copy"
                                    size: Theme.fontSizeSmall
                                    color: copyReplyArea.containsMouse ? Theme.primary : Theme.surfaceVariantText
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    text: "Copy"
                                    color: copyReplyArea.containsMouse ? Theme.primary : Theme.surfaceVariantText
                                    font.family: Theme.fontFamily
                                    font.pixelSize: Theme.fontSizeSmall
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            MouseArea {
                                id: copyReplyArea
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.copy(reply.text, "Answer")
                            }
                        }
                    }
                }
            }

            Component {
                id: textBlock

                Text {
                    property var block: ({})
                    text: block.text ?? ""
                    textFormat: Text.MarkdownText
                    wrapMode: Text.Wrap
                    color: Theme.surfaceText
                    linkColor: Theme.primary
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSizeMedium
                    onLinkActivated: link => Qt.openUrlExternally(link)
                }
            }

            Component {
                id: codeBlock

                Rectangle {
                    property var block: ({})
                    implicitHeight: codeColumn.implicitHeight + Theme.spacingS * 2
                    radius: Theme.cornerRadiusSmall
                    color: Theme.surfaceContainerHighest

                    Column {
                        id: codeColumn
                        anchors.fill: parent
                        anchors.margins: Theme.spacingS
                        spacing: Theme.spacingXS

                        Item {
                            width: parent.width
                            height: Math.max(langLabel.implicitHeight, copyIcon.size)

                            Text {
                                id: langLabel
                                anchors.verticalCenter: parent.verticalCenter
                                text: block.lang || "code"
                                color: Theme.surfaceVariantText
                                font.family: Theme.monoFontFamily
                                font.pixelSize: Theme.fontSizeSmall
                            }

                            DIcon {
                                id: copyIcon
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                name: "content_copy"
                                size: Theme.fontSizeMedium
                                color: copyArea.containsMouse ? Theme.primary : Theme.surfaceVariantText

                                MouseArea {
                                    id: copyArea
                                    anchors.fill: parent
                                    anchors.margins: -Theme.spacingXS
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.copy(block.text, "Code")
                                }
                            }
                        }

                        Text {
                            width: parent.width
                            text: block.text ?? ""
                            textFormat: Text.PlainText
                            wrapMode: Text.WrapAnywhere
                            color: Theme.surfaceText
                            font.family: Theme.monoFontFamily
                            font.pixelSize: Theme.fontSizeSmall
                        }
                    }
                }
            }
        }
    }
}
