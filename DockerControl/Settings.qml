import QtQuick
import qs.Common
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "dockerControl"

    StringSetting {
        settingKey: "dockerBinary"
        label: "Docker binary"
        description: "docker, or a full path. Podman's docker-compatible CLI may work but isn't tested."
        placeholder: "docker"
        defaultValue: ""
    }

    StringSetting {
        settingKey: "terminal"
        label: "Terminal command"
        description: "Used for Logs and Shell; the docker command is appended. Empty uses $TERMINAL -e."
        placeholder: "ghostty -e"
        defaultValue: ""
    }
}
