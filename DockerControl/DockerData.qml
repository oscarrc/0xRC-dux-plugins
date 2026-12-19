import QtQuick
import Quickshell
import Quickshell.Io
import qs.Services
import "docker.js" as D

// Runs the docker CLI and holds its state. One instance per bar widget.
Item {
    id: root

    property string binary: "docker"
    property string terminal: ""
    // Set while the Overview tab is visible; docker stats is only polled then.
    property bool statsActive: false

    property bool available: true
    property string errorText: ""
    property bool loaded: false
    property var containers: []
    property var images: []
    property var volumes: []
    property var stats: ({})
    property bool busy: actionProc.running

    readonly property var running: containers.filter(c => c.running)
    readonly property bool warn: containers.some(c => c.state === "restarting" || (c.running && c.health === "unhealthy"))
    readonly property var danglingImages: images.filter(i => i.dangling)
    readonly property var unusedImages: images.filter(i => i.containers === 0)
    readonly property var unusedVolumes: volumes.filter(v => v.links === 0)
    readonly property var stoppedContainers: containers.filter(c => !c.running && c.state !== "paused")

    property var _queue: []

    function refresh() {
        if (!dfProc.running)
            dfProc.running = true;
    }

    // args without the binary, e.g. ["rm", id]; label is used in the error toast
    function run(args, label) {
        _queue.push({ args: args, label: label });
        _next();
    }

    function _next() {
        if (actionProc.running || _queue.length === 0)
            return;
        const job = _queue.shift();
        actionProc.label = job.label;
        actionProc.command = [binary].concat(job.args);
        actionProc.running = true;
    }

    function openTerminal(args) {
        const cmd = [binary].concat(args);
        if (terminal.trim())
            Quickshell.execDetached(terminal.trim().split(/\s+/).concat(cmd));
        else
            Quickshell.execDetached(["sh", "-c", '"${TERMINAL:-xterm}" -e "$@"', "sh"].concat(cmd));
    }

    Component.onCompleted: {
        refresh();
        eventsProc.running = true;
    }

    Process {
        id: dfProc
        command: [root.binary, "system", "df", "-v", "--format", "{{json .}}"]
        // Output arrives after (or around) the exit signal, so parse it when the stream closes.
        stdout: StdioCollector {
            onStreamFinished: {
                if (!text.trim())
                    return;
                try {
                    const parsed = D.parseSystemDf(text);
                    root.containers = parsed.containers;
                    root.images = parsed.images;
                    root.volumes = parsed.volumes;
                    root.available = true;
                    root.errorText = "";
                    root.loaded = true;
                } catch (e) {
                    root.errorText = "could not read docker output";
                }
            }
        }
        stderr: StdioCollector {
            id: dfErr
        }
        onExited: code => {
            if (code !== 0) {
                root.available = false;
                root.loaded = true;
                root.errorText = dfErr.text.trim().split("\n").pop() || "docker is not available";
            }
        }
    }

    Process {
        id: statsProc
        command: [root.binary, "stats", "--no-stream", "--format", "{{json .}}"]
        stdout: StdioCollector {
            onStreamFinished: root.stats = D.parseStats(text)
        }
    }

    Timer {
        // docker stats --no-stream itself takes ~1-2s to sample, so this is roughly a 4s cadence
        interval: 2000
        repeat: true
        triggeredOnStart: true
        running: root.statsActive && root.available && root.running.length > 0
        onTriggered: if (!statsProc.running) statsProc.running = true
    }

    Process {
        id: eventsProc
        command: [root.binary, "events", "--format", "{{json .Type}}", "--filter", "type=container", "--filter", "type=image", "--filter", "type=volume"]
        stdout: SplitParser {
            onRead: debounce.restart()
        }
        // The daemon went away (or never came up): show that, and keep trying to reattach.
        onExited: {
            root.refresh();
            retry.start();
        }
    }

    Timer {
        id: debounce
        interval: 400
        onTriggered: root.refresh()
    }

    Timer {
        id: retry
        interval: 10000
        onTriggered: eventsProc.running = true
    }

    Process {
        id: actionProc
        property string label: ""
        stderr: StdioCollector {
            id: actionErr
        }
        onExited: code => {
            if (code !== 0)
                ToastService.showError(label + " failed", actionErr.text.trim());
            root.refresh();
            root._next();
        }
    }
}
