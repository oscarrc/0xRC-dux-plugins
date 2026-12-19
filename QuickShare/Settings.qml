import QtQuick
import qs.Common
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "quickShare"

    ToggleSetting {
        settingKey: "visible"
        label: "Visible to nearby devices"
        description: "Advertise this computer so phones can send to it. Sending works either way."
        defaultValue: true
    }

    ToggleSetting {
        settingKey: "search"
        label: "Search for nearby devices"
        description: "Look for phones to send to (Wi-Fi discovery, and a Bluetooth beacon while the popout is open). Receiving works either way."
        defaultValue: true
    }

    StringSetting {
        settingKey: "deviceName"
        label: "Device name"
        description: "Shown on the phone. Empty uses the hostname."
        placeholder: "my-laptop"
        defaultValue: ""
    }

    StringSetting {
        settingKey: "downloads"
        label: "Save received files to"
        description: "Empty uses your XDG Downloads folder."
        placeholder: "~/Downloads"
        defaultValue: ""
    }
}
