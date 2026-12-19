import QtQuick
import qs.Common
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "aiUsage"

    ToggleSetting { settingKey: "showClaude"; label: "Claude"; defaultValue: true }
    ToggleSetting { settingKey: "showCodex"; label: "Codex"; defaultValue: true }
    ToggleSetting { settingKey: "showOpencode"; label: "opencode"; defaultValue: true }

    SliderSetting {
        settingKey: "refreshMinutes"
        label: "Refresh every"
        defaultValue: 5
        minimum: 1
        maximum: 60
        unit: " min"
    }

    SliderSetting {
        settingKey: "backgroundOpacity"
        label: "Background Opacity"
        defaultValue: 80
        minimum: 0
        maximum: 100
        unit: "%"
    }
}
