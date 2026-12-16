import QtQuick
import qs.services

// One cell of the bar (ADR 0187): square, the bar's full height, a row of
// icons and text. `page` is the panel it opens; while that panel is open
// the cell is lit (the accent line on its top edge) and the panel stands
// over it, because the cell tells Ui where its middle is. `label` names it
// for a screen reader (audit UI-6).
Item {
    id: root
    property string page: ""
    property string label: ""
    property bool lit: page !== "" && Ui.page === page
    property bool alert: false
    property real horizontalPadding: 12
    property real spacing: 8
    readonly property color ink: alert ? Theme.danger : (lit ? Theme.accent : (mouse.containsMouse ? Theme.text : Theme.subtext))
    property string screenName: ""
    default property alias content: row.data
    signal clicked

    implicitWidth: row.implicitWidth + horizontalPadding * 2
    implicitHeight: parent ? parent.height : 40
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: root.activate()

    function activate() {
        if (root.page !== "") Ui.toggle(root.page);
        root.clicked();
    }
    function report() {
        if (root.page === "" || root.screenName === "" || !root.visible) return;
        const p = root.mapToItem(null, root.width / 2, 0);
        Ui.setAnchor(root.page, root.screenName, Math.round(p.x));
    }
    onXChanged: Qt.callLater(report)
    onWidthChanged: Qt.callLater(report)
    onVisibleChanged: Qt.callLater(report)
    Component.onCompleted: Qt.callLater(report)

    Rectangle {
        anchors.fill: parent
        color: root.alert ? Theme.dangerSoft : (root.lit ? Theme.raised : (mouse.containsMouse ? Theme.raised : "transparent"))
        Behavior on color { ColorAnimation { duration: Theme.motion } }
    }
    // Lit: a 2 px saffron line along the top edge, the side the panel opens.
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 2
        color: Theme.accent
        opacity: root.lit ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }
    }
    Row {
        id: row
        anchors.centerIn: parent
        spacing: root.spacing
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.activate()
    }
}
