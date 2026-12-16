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
    // false: a left click only runs `clicked` (the layout cell switches
    // layout) and a right click opens the panel.
    property bool clickOpens: true
    // Bar mode (SUPER+X, ADR 0190): the key that runs this cell, shown on
    // it while the mode is on; `stays` keeps the mode on after it (a
    // switch: flip several in a row).
    property string letter: ""
    property bool stays: false
    property bool selected: false
    // Said on hover, after a moment; the label when not set.
    property string tip: label
    default property alias content: row.data
    signal clicked
    signal middleClicked

    readonly property bool badged: Ui.barMode && letter !== ""
    implicitWidth: row.implicitWidth + horizontalPadding * 2 + (badged ? 20 : 0)
    Behavior on implicitWidth { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
    implicitHeight: parent ? parent.height : 40
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: root.activate()

    function activate() {
        if (root.page !== "" && root.clickOpens) Ui.toggle(root.page);
        root.clicked();
    }
    function secondary() {
        if (root.page !== "") Ui.toggle(root.page);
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
        anchors.horizontalCenterOffset: root.badged ? 10 : 0
        spacing: root.spacing
    }
    // Its letter, in the top-left corner, while bar mode is on.
    Rectangle {
        visible: root.badged
        x: 8
        anchors.verticalCenter: parent.verticalCenter
        width: 16; height: 16
        color: root.selected ? Theme.accent : Theme.base
        border.color: Theme.accent
        border.width: Theme.borderWidth
        Text {
            anchors.centerIn: parent
            text: root.letter
            font.family: Theme.fontMono
            font.pixelSize: 10
            font.weight: Font.Bold
            color: root.selected ? Theme.accentInk : Theme.accent
        }
    }
    // The cell the arrows are on.
    Rectangle {
        anchors.fill: parent
        visible: Ui.barMode && root.selected
        color: "transparent"
        border.color: Theme.accent
        border.width: Theme.borderWidth
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        onClicked: m => m.button === Qt.RightButton ? root.secondary() : (m.button === Qt.MiddleButton ? root.middleClicked() : root.activate())
    }
    BarTip { target: root; hovered: mouse.containsMouse && Ui.page === ""; text: root.tip; keys: root.page !== "" ? Shortcuts.of(root.page) : [] }
}
