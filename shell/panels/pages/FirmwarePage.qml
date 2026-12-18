import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Firmware (ADR 0221): each device's firmware version as fwupd reads it,
// with no network, from the start; whether its maker offers an update; and
// when one cannot be applied, why, in plain words. Updates are off until the
// person says yes to the words below; they can be turned off again here.
// An update asks once more and says what cannot be undone.
FocusScope {
    id: root
    property Item first: consentRow.visible ? consentRow : (checkRow.visible ? checkRow : null)
    readonly property int preferredWidth: 480
    implicitHeight: col.implicitHeight
    readonly property var s: Firmware.st
    // The device whose update asks once more ("" when none).
    property string armed: ""

    Component.onCompleted: Firmware.load()
    // The status comes after the panel opens: the first row then takes the
    // keys.
    Connections {
        target: Firmware
        function onLoadedChanged() {
            if (root.first)
                root.first.forceActiveFocus();
        }
    }

    function headline() {
        if (!Firmware.loaded)
            return "Reading the firmware";
        if (root.s.problem)
            return "Firmware cannot be read";
        if (Firmware.updates > 0)
            return Firmware.updates === 1 ? "1 firmware update" : Firmware.updates + " firmware updates";
        if (!Firmware.on)
            return "Firmware updates are off";
        return root.s.checked ? "Firmware is up to date" : "Not checked yet";
    }
    function press(d) {
        if (d.state !== "update" || Firmware.busy !== "")
            return;
        if (root.armed !== d.id) {
            root.armed = d.id;
            return;
        }
        root.armed = "";
        Firmware.update(d.id);
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            title: "Firmware"
            onBack: Ui.back()
        }

        // The answer first.
        Column {
            Layout.fillWidth: true
            Layout.topMargin: 8
            Layout.bottomMargin: 8
            spacing: 2
            Label {
                width: parent.width
                text: root.headline()
                font.pixelSize: Math.round(24 * Appearance.textScale)
                strong: true
            }
            Label {
                width: parent.width
                visible: text !== ""
                text: root.s.problem || ""
                small: true
                color: Theme.muted
                wrapMode: Text.Wrap
                elide: Text.ElideNone
            }
        }

        // Consent, asked in words, once.
        Label {
            Layout.fillWidth: true
            visible: Firmware.loaded && !Firmware.on && !root.s.problem
            text: root.s.consent_words || ""
            small: true
            color: Theme.subtext
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }
        PanelRow {
            id: consentRow
            Layout.fillWidth: true
            visible: Firmware.loaded && !Firmware.on && !root.s.problem
            icon: "download"
            title: "Turn on firmware updates"
            busy: Firmware.busy === "consent"
            onActivated: Firmware.setConsent(true)
        }
        PanelRow {
            id: checkRow
            Layout.fillWidth: true
            visible: Firmware.on && !root.s.problem
            icon: "refresh"
            title: "Check for updates"
            detail: "asks the LVFS"
            busy: Firmware.busy === "refresh"
            onActivated: Firmware.refresh()
        }
        PanelRow {
            Layout.fillWidth: true
            visible: Firmware.on
            icon: "x"
            title: "Turn off firmware updates"
            busy: Firmware.busy === "consent"
            onActivated: Firmware.setConsent(false)
        }

        // Why the computer's own firmware cannot be updated now, if it cannot.
        Repeater {
            model: Firmware.notes
            delegate: Label {
                required property var modelData
                Layout.fillWidth: true
                Layout.topMargin: 4
                text: modelData
                small: true
                color: Theme.muted
                wrapMode: Text.Wrap
                elide: Text.ElideNone
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: Firmware.devices.length > 0
            text: "Devices"
        }
        Repeater {
            model: Firmware.devices
            delegate: ColumnLayout {
                id: dev
                required property var modelData
                Layout.fillWidth: true
                spacing: 0
                PanelRow {
                    Layout.fillWidth: true
                    icon: dev.modelData.system ? "settings" : "chip"
                    title: dev.modelData.name
                    value: dev.modelData.state === "update" ? dev.modelData.version + " → " + dev.modelData.update.version : (dev.modelData.version || "")
                    valueColor: dev.modelData.state === "update" ? Theme.accent : Theme.subtext
                    armed: root.armed === dev.modelData.id
                    busy: Firmware.updating === dev.modelData.id
                    onActivated: root.press(dev.modelData)
                }
                Label {
                    Layout.fillWidth: true
                    Layout.leftMargin: 40
                    Layout.bottomMargin: 4
                    text: root.armed === dev.modelData.id ? "Press again to update. A snapshot is taken first. " + (root.s.cannot_undo || "") : dev.modelData.why
                    small: true
                    color: root.armed === dev.modelData.id ? Theme.text : Theme.muted
                    wrapMode: Text.Wrap
                    elide: Text.ElideNone
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["↑↓", "Move"], ["Enter", "Choose"], ["Esc", "Close"]]
        }
    }
}
