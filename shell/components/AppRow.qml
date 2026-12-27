import QtQuick
import qs.services

// A row that names an app (ADR 0259), as a panel row is drawn (PanelRow,
// Feel): at its start a line icon, or the app's own icon when `app` is
// set (its icon from the icon theme or its desktop file, else its first
// letter, as AppMark draws it); its name and one quiet line; at its end the
// app it stands for now (its icon and name), or a check when it is the one
// in use. Enter or Space runs `activated`; `say()` puts what just happened
// at its end for a moment. Mirrors in a right-to-left page.
FocusScope {
    id: root
    property string icon: ""
    // The app at the row's start, by its icon name: a row of one app.
    property string appIcon: ""
    property string appName: ""
    property string title: ""
    property string detail: ""
    // The app at the row's end: the one a kind opens in now.
    property string valueIcon: ""
    property string value: ""
    property bool valueQuiet: false
    // The app in use: a check at the end.
    property bool current: false
    property bool open: false
    property bool busy: false
    readonly property bool selected: activeFocus
    signal activated

    implicitHeight: root.detail !== "" ? 52 : 44
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: root.title
    Accessible.description: root.said !== "" ? root.said : [root.value, root.current ? "in use" : "", root.detail].filter(s => s !== "").join(", ")
    Accessible.focusable: true
    Accessible.onPressAction: root.activated()

    property string said: ""
    // A kept change is a green tick alone, the word still read out.
    readonly property bool kept: said === "Kept"
    function say(text) {
        root.said = text;
        sayTimer.restart();
    }
    Timer {
        id: sayTimer
        interval: 1800
        onTriggered: root.said = ""
    }

    Keys.onPressed: event => {
        Ui.key(event);
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            root.activated();
            event.accepted = true;
        }
    }

    Feel {
        selected: root.selected
        held: root.open
        busy: root.busy
    }

    Item {
        id: lead
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: root.appName !== "" ? 24 : 16
        height: width
        Icon {
            anchors.centerIn: parent
            visible: root.appName === ""
            name: root.icon
            size: 16
            color: root.selected || root.open ? Theme.accent : Theme.subtext
        }
        AppMark {
            anchors.fill: parent
            visible: root.appName !== ""
            size: 24
            usePicture: false
            row: ({
                    icon: root.appIcon,
                    app: root.appName
                })
        }
    }
    Column {
        anchors.left: lead.right
        anchors.leftMargin: 12
        anchors.right: tail.left
        anchors.rightMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        // Set, so a right-to-left page mirrors it to the right.
        Label {
            width: parent.width
            horizontalAlignment: Text.AlignLeft
            text: root.title
            color: root.selected || root.current ? Theme.text : Theme.subtext
        }
        Label {
            width: parent.width
            visible: root.detail !== ""
            horizontalAlignment: Text.AlignLeft
            text: root.detail
            small: true
            color: Theme.muted
        }
    }
    Row {
        id: tail
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
        // At most half the row, the name cut short past that.
        readonly property real room: root.width / 2
        AppMark {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.said === "" && root.valueIcon !== "" && root.value !== ""
            size: 18
            usePicture: false
            row: ({
                    icon: root.valueIcon,
                    app: root.value
                })
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, tail.room - 26)
            visible: text !== ""
            text: root.kept ? "" : root.said !== "" ? "✓ " + root.said : root.value
            small: true
            color: root.said !== "" ? Theme.success : root.valueQuiet ? Theme.muted : root.selected ? Theme.accent : Theme.text
        }
        Icon {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.kept
            name: "check"
            size: 16
            weight: 2
            color: Theme.success
        }
        Icon {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.current && root.said === ""
            name: "check"
            size: 16
            color: Theme.accent
        }
        Icon {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.appName === "" && root.said === ""
            name: "chevron-right"
            size: 14
            rotation: root.open ? 90 : (root.LayoutMirroring.enabled ? 180 : 0)
            color: root.selected ? Theme.accent : Theme.muted
        }
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            root.forceActiveFocus();
            root.activated();
        }
    }
}
