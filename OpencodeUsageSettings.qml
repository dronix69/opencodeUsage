import QtQuick
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "opencodeUsage"

    StyledText {
        width: parent.width
        text: I18n.trFor("opencodeUsage", "Local OpenCode session spending, read from opencode.db.")
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
        wrapMode: Text.WordWrap
    }

    SliderSetting {
        settingKey: "refreshInterval"
        label: I18n.trFor("opencodeUsage", "Refresh Interval")
        description: I18n.trFor("opencodeUsage", "How often to re-read the database and request your OpenCode Go limits from opencode.ai.")
        defaultValue: 60
        minimum: 15
        maximum: 300
        unit: "sec"
    }

    ToggleSetting {
        settingKey: "showCostInBar"
        label: I18n.trFor("opencodeUsage", "Show Cost in Bar")
        description: I18n.trFor("opencodeUsage", "Show today's cost in the bar pill instead of today's tokens.")
        defaultValue: false
    }

    SliderSetting {
        settingKey: "costAlertUsd"
        label: I18n.trFor("opencodeUsage", "Daily Cost Alert")
        description: I18n.trFor("opencodeUsage", "Turn the bar pill red when today's cost reaches this amount. 0 disables the alert.")
        defaultValue: 0
        minimum: 0
        maximum: 20
        unit: "USD"
    }
}
