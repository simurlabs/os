import QtQuick
import Quickshell
import Quickshell.Widgets
import qs.services

// A notification's mark (ADR 0194): the picture it sent (a person, an
// album), else its app's icon from the icon theme or its desktop entry,
// else the app's first letter on a raised square.
// ADR 0225: the centre's group header asks for the app's icon only
// (`usePicture: false`) and, when the app has none, a line icon in its
// place (`lineIcon`).
Item {
    id: root
    property var row: null
    property real size: 32
    property bool usePicture: true
    property string lineIcon: ""
    width: size
    height: size

    readonly property string picture: {
        const i = root.row && root.usePicture ? root.row.image : "";
        if (i === "") return "";
        if (i.startsWith("/")) return "file://" + i;
        return i.startsWith("image://") || i.startsWith("file://") ? i : "";
    }
    readonly property string iconSource: {
        if (!root.row) return "";
        const named = root.row.icon || "";
        if (named.startsWith("/")) return "file://" + named;
        if (named.startsWith("file://") || named.startsWith("image://")) return named;
        const entry = DesktopEntries.heuristicLookup(named !== "" ? named : root.row.app);
        const name = entry && entry.icon ? entry.icon : named;
        return name !== "" ? Quickshell.iconPath(name, true) : "";
    }

    Rectangle {
        anchors.fill: parent
        visible: root.picture === "" && root.iconSource === "" && root.lineIcon === ""
        color: Theme.raised
        border.color: Theme.border
        border.width: Theme.borderWidth
        Text {
            anchors.centerIn: parent
            text: root.row ? (root.row.app || "?").charAt(0).toUpperCase() : ""
            font.family: Theme.font
            font.features: { "tnum": 1 }
            font.pixelSize: root.size * 0.45
            font.weight: Font.Bold
            color: Theme.accent
        }
    }
    Icon {
        anchors.centerIn: parent
        visible: root.picture === "" && root.iconSource === "" && root.lineIcon !== ""
        name: root.lineIcon
        size: root.size
        weight: 2
        color: Theme.subtext
    }
    IconImage {
        anchors.fill: parent
        visible: root.picture === "" && root.iconSource !== ""
        source: root.iconSource
        implicitSize: root.size
    }
    Image {
        anchors.fill: parent
        visible: root.picture !== ""
        source: root.picture
        sourceSize.width: root.size * 2
        sourceSize.height: root.size * 2
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
    }
}
