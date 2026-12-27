import QtQuick
import qs.services

// One of a few options. Left/Right (H/L) choose, as drawn on the screen.
// `label` names the choice for a screen reader (audit UI-6); each option
// is a radio button.
Rectangle {
    id: root
    property var options: []      // [{ id, label, icon }]
    property string current: ""
    property string label: ""
    // Saman (2026-12-24): each option its own button, side by side with a
    // gap, no well behind them; the chosen one filled with the accent.
    property bool apart: false
    readonly property real gap: apart ? 8 : 0
    // False where the keys stay elsewhere (a control in the menu's search
    // results, ADR 0306): a click chooses without taking focus, and Tab
    // passes it by.
    property bool takesFocus: true
    signal chosen(string id)

    Accessible.role: Accessible.List
    Accessible.name: label
    Accessible.description: index() >= 0 ? options[index()].label : ""
    Accessible.focusable: takesFocus

    implicitHeight: 40
    radius: Theme.radiusSmall
    // ADR 0286: a well with a hairline; the chosen option a bright pill
    // that glides to the next choice. Chosen by the keyboard: a quiet warm
    // fill, no ring (ADR 0200 rule 3, ADR 0202).
    color: apart ? "transparent" : (activeFocus && Ui.keysShown ? Qt.tint(Qt.alpha(Theme.raised, 0.75), Theme.glassHover) : Qt.alpha(Theme.raised, 0.75))
    border.width: apart ? 0 : 1
    border.color: Qt.alpha(Theme.border, 0.9)
    Behavior on color {
        ColorAnimation {
            duration: Theme.motion / 2
        }
    }
    activeFocusOnTab: takesFocus

    function index() {
        for (let i = 0; i < options.length; i++)
            if (options[i].id === current)
                return i;
        return -1;
    }
    // In a right-to-left page the options are drawn mirrored: Left goes to
    // the next one, Right to the one before (ADR 0255).
    Keys.onPressed: event => {
        Ui.key(event, true);
        const i = index();
        const back = event.key === Qt.Key_H || (event.key === (root.LayoutMirroring.enabled ? Qt.Key_Right : Qt.Key_Left));
        const fwd = event.key === Qt.Key_L || (event.key === (root.LayoutMirroring.enabled ? Qt.Key_Left : Qt.Key_Right));
        if (back && i > 0) {
            root.chosen(options[i - 1].id);
            event.accepted = true;
        } else if (fwd && i < options.length - 1) {
            root.chosen(options[i + 1].id);
            event.accepted = true;
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right)
            event.accepted = true;
    }

    // The pill under the chosen option, gliding from one to the next.
    Rectangle {
        id: pill
        readonly property real cell: (root.width - 8) / Math.max(1, root.options.length)
        readonly property int at: root.index()
        visible: at >= 0 && !root.apart
        x: 4 + (root.LayoutMirroring.enabled ? root.options.length - 1 - at : at) * cell
        y: 4
        width: cell
        height: root.height - 8
        radius: Math.max(0, Theme.radiusSmall - 3)
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop {
                position: 0
                color: Theme.accent
            }
            GradientStop {
                position: 1
                color: Qt.lighter(Theme.accent, 1.22)
            }
        }
        Behavior on x {
            NumberAnimation {
                duration: Theme.motion
                easing.type: Easing.OutCubic
            }
        }
    }

    Row {
        anchors.fill: parent
        anchors.margins: root.apart ? 0 : 4
        spacing: root.gap
        Repeater {
            model: root.options
            Item {
                id: opt
                required property var modelData
                readonly property bool chosen: modelData.id === root.current
                width: (parent.width - root.gap * (root.options.length - 1)) / root.options.length
                height: parent.height
                // Apart: the button itself.
                Rectangle {
                    visible: root.apart
                    anchors.fill: parent
                    radius: Theme.radiusSmall
                    color: opt.chosen ? Theme.accent : ((root.activeFocus && Ui.keysShown) || (hover.containsMouse && !Ui.keysShown)) ? Qt.tint(Qt.alpha(Theme.raised, 0.75), Theme.glassHover) : Qt.alpha(Theme.raised, 0.75)
                    border.width: opt.chosen ? 0 : 1
                    border.color: ((root.activeFocus && Ui.keysShown) || (hover.containsMouse && !Ui.keysShown)) ? Theme.glassEdge : Qt.alpha(Theme.border, 0.9)
                    Behavior on color {
                        ColorAnimation {
                            duration: Theme.motion / 2
                        }
                    }
                }
                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData.label
                Accessible.checkable: true
                Accessible.checked: chosen
                Accessible.onPressAction: root.chosen(modelData.id)
                Row {
                    anchors.centerIn: parent
                    spacing: 6
                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: modelData.icon !== undefined
                        name: modelData.icon || ""
                        size: 16
                        color: parent.parent.chosen ? Theme.base : ((hover.containsMouse && !Ui.keysShown) ? Theme.text : Theme.subtext)
                    }
                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        font.pixelSize: 13
                        strong: parent.parent.chosen
                        color: parent.parent.chosen ? Theme.base : ((hover.containsMouse && !Ui.keysShown) ? Theme.text : Theme.subtext)
                    }
                }
                MouseArea {
                    id: hover
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.takesFocus)
                            root.forceActiveFocus();
                        root.chosen(modelData.id);
                    }
                }
            }
        }
    }
}
