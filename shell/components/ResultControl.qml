import QtQuick
import qs.services

// ADR 0306: a search result that is a setting answers with the setting
// itself, live: a glass slider with its value for brightness and volume,
// a switch for Wi-Fi, Bluetooth and the switches, the power modes this
// machine has. MenuText.controlOf says which control an entry is; the value
// comes from LiveSettings, which the row's keys move too.
Item {
    id: root
    property var control: null
    property bool selected: false
    readonly property string kind: control ? control.kind : ""
    readonly property string what: control ? control.what : ""
    readonly property var level: kind === "slider" ? LiveSettings.level(what) : null

    implicitWidth: kind === "slider" ? 236 : kind === "choice" ? 120 * LiveSettings.profiles.length : kind === "toggle" ? 42 : 0
    implicitHeight: 32
    visible: LiveSettings.has(control)

    Row {
        visible: root.kind === "slider"
        // A level and its figures read left to right in either direction.
        LayoutMirroring.enabled: false
        LayoutMirroring.childrenInherit: true
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: 6
        LineSlider {
            width: 190
            anchors.verticalCenter: parent.verticalCenter
            icon: root.what === "brightness" ? "sun" : "volume"
            value: root.level === null ? 0 : root.level
            muted: LiveSettings.muted(root.what)
            Accessible.name: root.control ? root.control.label : ""
            onMoved: v => LiveSettings.setLevel(root.what, v)
            onIconPressed: LiveSettings.toggleMute(root.what)
        }
        // The value, its figures rolling as it moves, flush with the
        // row's edge like a switch's.
        Item {
            anchors.verticalCenter: parent.verticalCenter
            width: 40
            height: value.implicitHeight
            RollingText {
                id: value
                anchors.right: parent.right
                text: root.level === null ? "" : Math.round(root.level * 100) + "%"
                color: root.selected ? Theme.text : Theme.subtext
                font.pixelSize: Math.round(13 * Appearance.textScale)
            }
        }
    }
    Toggle {
        visible: root.kind === "toggle"
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        on: LiveSettings.on(root.what)
        label: root.control ? root.control.label : ""
        // The keys stay in the menu's search field: typing, Escape and
        // Shift+Enter keep working after a click (the row's keys move it).
        takesFocus: false
        onToggled: LiveSettings.flip(root.what)
    }
    Segmented {
        visible: root.kind === "choice"
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: 120 * LiveSettings.profiles.length
        implicitHeight: 32
        label: root.control ? root.control.label : ""
        takesFocus: false
        // The modes this machine has, in the Battery panel's words.
        options: LiveSettings.profiles
        current: LiveSettings.chosen(root.what) || ""
        onChosen: id => LiveSettings.choose(root.what, id)
    }
}
