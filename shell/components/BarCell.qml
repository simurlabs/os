import QtQuick
import qs.services

// One cell of the bar (ADR 0187): square, the bar's full height, a row of
// icons and text. `page` is the panel it opens; while that panel is open
// the cell is lit and the panel stands over it, because the cell tells Ui
// where its middle is and how wide it is. How it answers the pointer, a
// press, the keys and its open panel is CellFace (ADR 0256). `label`
// names it for a screen reader (audit UI-6).
Item {
    id: root
    property string page: ""
    property string label: ""
    // Open only on the bar of the screen its panel stands on (ADR 0256).
    property bool lit: page !== "" && Ui.page === page && (Ui.panelScreen === "" || screenName === "" || Ui.panelScreen === screenName)
    property bool alert: false
    property real horizontalPadding: 12
    property real spacing: 8
    // Under a pointer that hovers (a mouse or a touchpad; a finger never
    // leaves a cell lit), while the cell is shown; or forced for a preview
    // (SIMURVAN_DEBUG_HOVER=<the cell's letter>; Ui reads it once).
    readonly property bool hovered: visible && (hover.hovered || (Ui.debugHover !== "" && Ui.debugHover === letter))
    readonly property color ink: alert ? Theme.danger : (lit ? Theme.accent : (hovered || (Ui.barMode && selected) ? Theme.text : Theme.subtext))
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
    // Never animated (ADR 0256): bar mode unfolds in one frame, and nothing
    // a hover, a press or an open panel does changes a cell's size.
    // Whole pixels, so cells side by side meet without a seam at any scale.
    implicitWidth: Math.ceil(row.implicitWidth + horizontalPadding * 2 + (badged ? 20 : 0))
    implicitHeight: parent ? parent.height : 34
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: root.activate()

    // A click on a cell with a panel opens it, or hands the open panel
    // over to it in one click (ADR 0256); a click on any other cell closes
    // the panel that is open.
    function activate() {
        if (root.page !== "" && root.clickOpens) Ui.toggle(root.page);
        else if (Ui.page !== "" && Ui.page !== root.page) Ui.close();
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

    CellFace {
        id: face
        hovered: root.hovered
        pressed: mouse.pressed
        open: root.lit
        focused: Ui.barMode && root.selected
        alert: root.alert
        threaded: root.page !== ""
        press: row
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
            font.family: Theme.font
            font.features: { "tnum": 1 }
            font.pixelSize: 10
            font.weight: Font.Bold
            color: root.selected ? Theme.accentInk : Theme.accent
        }
    }
    HoverHandler {
        id: hover
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        cursorShape: Qt.PointingHandCursor
        onHoveredChanged: if (!hovered) root.tipHeld = false
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        onPressed: root.tipHeld = true
        onClicked: m => m.button === Qt.RightButton ? root.secondary() : (m.button === Qt.MiddleButton ? root.middleClicked() : root.activate())
    }
    // A press puts the tip away until the pointer leaves and comes back.
    property bool tipHeld: false
    BarTip { objectName: "barTip"; target: root; hovered: root.visible && hover.hovered && Ui.page === "" && !root.tipHeld; text: root.tip; keys: root.page !== "" ? Shortcuts.of(root.page) : [] }
}
