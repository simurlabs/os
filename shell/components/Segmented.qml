import QtQuick
import qs.services

// One of a few options. Left/Right (H/L) choose. `label` names the
// choice for a screen reader (audit UI-6); each option is a radio button.
Rectangle {
    id: root
    property var options: []      // [{ id, label, icon }]
    property string current: ""
    property string label: ""
    signal chosen(string id)

    Accessible.role: Accessible.List
    Accessible.name: label
    Accessible.description: index() >= 0 ? options[index()].label : ""
    Accessible.focusable: true

    implicitHeight: 38
    radius: Theme.radiusControl
    // Chosen by the keyboard: a quiet warm fill, no ring (ADR 0200 rule 3;
    // a ring inside the panel's frame read as a second frame, ADR 0202).
    color: activeFocus ? Theme.accentSoft : Theme.raised
    Behavior on color { ColorAnimation { duration: Theme.motion / 2 } }
    activeFocusOnTab: true

    function index() {
        for (let i = 0; i < options.length; i++) if (options[i].id === current) return i;
        return -1;
    }
    Keys.onPressed: event => {
        const i = index();
        if ((event.key === Qt.Key_Left || event.key === Qt.Key_H) && i > 0) { root.chosen(options[i - 1].id); event.accepted = true; }
        else if ((event.key === Qt.Key_Right || event.key === Qt.Key_L) && i < options.length - 1) { root.chosen(options[i + 1].id); event.accepted = true; }
        else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) event.accepted = true;
    }

    Row {
        anchors.fill: parent
        anchors.margins: 3
        Repeater {
            model: root.options
            Rectangle {
                required property var modelData
                width: (root.width - 6) / root.options.length
                height: parent.height
                radius: Math.max(0, Theme.radiusControl - 2)
                color: modelData.id === root.current ? Theme.surface : "transparent"
                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData.label
                Accessible.checkable: true
                Accessible.checked: modelData.id === root.current
                Accessible.onPressAction: root.chosen(modelData.id)
                Row {
                    anchors.centerIn: parent
                    spacing: 6
                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: modelData.icon !== undefined
                        name: modelData.icon || ""
                        size: 16
                        color: modelData.id === root.current ? Theme.accent : Theme.subtext
                    }
                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        font.pixelSize: 13
                        strong: modelData.id === root.current
                        color: modelData.id === root.current ? Theme.accent : Theme.subtext
                    }
                }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { root.forceActiveFocus(); root.chosen(modelData.id); } }
            }
        }
    }
}
