import QtQuick
import qs.Common
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "searchAssistant"

    readonly property bool apiProvider: ["lmstudio", "openai", "anthropic"].includes(provider.value)

    StringSetting {
        settingKey: "trigger"
        label: "Trigger"
        description: "Type this in the launcher, then your question."
        placeholder: "$"
        defaultValue: "$"
    }

    SelectionSetting {
        id: provider
        settingKey: "provider"
        label: "Provider"
        description: "Where questions go. OpenAI-compatible also covers OpenRouter, Groq, Ollama, llama.cpp and the like; Anthropic-compatible covers services that speak Anthropic's API. Claude Code, Codex and opencode use the installed CLI and its login, with no tools."
        options: [
            {
                label: "LM Studio",
                value: "lmstudio"
            },
            {
                label: "OpenAI-compatible",
                value: "openai"
            },
            {
                label: "Anthropic-compatible",
                value: "anthropic"
            },
            {
                label: "Claude Code",
                value: "claude"
            },
            {
                label: "Codex",
                value: "codex"
            },
            {
                label: "opencode",
                value: "opencode"
            }
        ]
        defaultValue: "lmstudio"
    }

    StringSetting {
        visible: root.apiProvider
        settingKey: "baseUrl"
        label: "Base URL"
        description: provider.value === "lmstudio" ? "Empty uses LM Studio on this computer (started if needed). Set it to reach LM Studio elsewhere, e.g. http://192.168.0.5:1234." : provider.value === "anthropic" ? "Empty uses https://api.anthropic.com." : "Empty uses https://api.openai.com/v1. Include the /v1 part, e.g. http://localhost:11434/v1 for Ollama."
        placeholder: provider.value === "anthropic" ? "https://api.anthropic.com" : provider.value === "openai" ? "https://api.openai.com/v1" : "this computer"
        defaultValue: ""
    }

    StringSetting {
        visible: provider.value === "openai" || provider.value === "anthropic"
        settingKey: "apiKey"
        label: "API key"
        description: "The key itself (saved in plain text), $NAME to read the environment variable NAME, or !command to use what a command prints, e.g. !secret-tool lookup service openai."
        placeholder: provider.value === "anthropic" ? "$ANTHROPIC_API_KEY" : "$OPENAI_API_KEY"
        defaultValue: ""
    }

    StringSetting {
        settingKey: "model"
        label: "Model"
        description: provider.value === "lmstudio" ? "Model key, e.g. google/gemma-4-31b-qat; loaded if needed and kept loaded. Empty uses the model already loaded." : !root.apiProvider ? "Passed to the CLI's --model; empty uses its default (" + (provider.value === "opencode" ? "e.g. anthropic/claude-sonnet-5-5" : provider.value === "claude" ? "e.g. sonnet or opus" : "e.g. a model your plan offers") + ")." : provider.value === "anthropic" ? "Model id, e.g. claude-sonnet-5-5." : "Model id, as the provider names it."
        placeholder: provider.value === "lmstudio" ? "the loaded model" : !root.apiProvider ? "the CLI's default" : ""
        defaultValue: ""
    }

    ToggleSetting {
        visible: provider.value === "anthropic"
        settingKey: "thinking"
        label: "Extended thinking"
        description: "Let the model reason before answering; the reasoning streams by above the answer."
        defaultValue: false
    }
}
