import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Touchpad (or Mouse, with no touchpad), its own page of the menu (ADR
// 0344), out of Keyboard: tap to click, natural scrolling, ignore while
// typing, the mouse wheel and the pointer's speed (ADR 0205), and the
// touchpad itself on or off. Every change applies at once and is kept; a
// switch says Enabled or Disabled, with a check while enabled (ADR 0344).
// Up and Down move, Enter or Space flips, Left and Right step; Esc closes
// the menu, Backspace goes back to System (ADR 0342).
FocusScope {
    id: root
    implicitHeight: col.implicitHeight
    signal back

    Component.onCompleted: {
        Pointer.refresh();
        root.refind();
    }
    Connections {
        target: Pointer
        function onLoadedChanged() {
            root.refind();
        }
    }

    function move(forward) {
        const cur = root.Window.activeFocusItem;
        const next = cur ? cur.nextItemInFocusChain(forward) : null;
        if (next && root.holds(next))
            next.forceActiveFocus();
    }
    function holds(item) {
        for (let p = item; p; p = p.parent)
            if (p === col)
                return true;
        return false;
    }
    // The first row shown takes the keys, once the pointer is read.
    function refind() {
        Qt.callLater(() => {
            if (root.holds(root.Window.activeFocusItem))
                return;
            const first = [padRow, mouseRow].find(r => r.visible);
            (first || root).forceActiveFocus();
        });
    }
    Keys.onPressed: event => {
        const k = event.key;
        Ui.keysShown = true;
        if (k === Qt.Key_Escape)
            Ui.launcherOpen = false;
        else if (k === Qt.Key_Backspace)
            root.back();
        else if (k === Qt.Key_Down || k === Qt.Key_J)
            move(true);
        else if (k === Qt.Key_Up || k === Qt.Key_K)
            move(false);
        else
            return;
        event.accepted = true;
    }

    readonly property string speedWord: Pointer.speed === 0 ? "Normal" : Pointer.speed > 0 ? "Faster +" + Pointer.speed : "Slower −" + (-Pointer.speed)

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            title: Pointer.touchpad ? "Touchpad" : "Mouse"
            showBack: true
            onBack: root.back()
        }
        // What went wrong, quietly, until the next change.
        Label {
            Layout.fillWidth: true
            visible: Pointer.error !== ""
            text: Pointer.error
            small: true
            wrapMode: Text.Wrap
            color: Theme.muted
        }
        ToggleRow {
            id: padRow
            visible: Pointer.loaded && Pointer.touchpad
            icon: "touchpad"
            title: "Touchpad"
            on: Pointer.touchpadEnabled
            onFlip: Pointer.setTouchpad(!Pointer.touchpadEnabled)
        }
        ToggleRow {
            id: tapRow
            visible: Pointer.loaded && Pointer.touchpad
            icon: "pointer"
            title: "Tap to click"
            on: Pointer.tapToClick
            onFlip: Pointer.setTap(!Pointer.tapToClick)
        }
        ToggleRow {
            id: naturalRow
            visible: Pointer.loaded && Pointer.touchpad
            icon: "arrow-up"
            title: "Natural scrolling"
            detail: "content follows your fingers"
            on: Pointer.naturalScroll
            onFlip: Pointer.setNatural(!Pointer.naturalScroll)
        }
        ToggleRow {
            id: whileTypingRow
            visible: Pointer.loaded && Pointer.touchpad
            icon: "keyboard"
            title: "Ignore while typing"
            on: Pointer.disableWhileTyping
            onFlip: Pointer.setWhileTyping(!Pointer.disableWhileTyping)
        }
        ToggleRow {
            id: mouseRow
            visible: Pointer.loaded
            icon: "mouse"
            title: Pointer.touchpad ? "Mouse scrolls naturally" : "Natural scrolling"
            detail: Pointer.touchpad ? "" : "content follows the wheel"
            on: Pointer.mouseNaturalScroll
            onFlip: Pointer.setMouseNatural(!Pointer.mouseNaturalScroll)
        }
        PanelRow {
            id: speedRow
            Layout.fillWidth: true
            visible: Pointer.loaded
            icon: "gauge"
            title: "Pointer speed"
            value: root.speedWord
            valueColor: Pointer.speed !== 0 ? Theme.accent : (selected ? Theme.text : Theme.subtext)
            steps: true
            atStart: Pointer.speed <= -10
            atEnd: Pointer.speed >= 10
            onStepped: by => Pointer.setSpeed(Pointer.speed + by)
            onActivated: Pointer.setSpeed(0)
        }
    }

    // A plain row that is on or off: Enter, Space, Left or Right flips it.
    // It says Enabled, with a check, or Disabled; read out the same.
    component ToggleRow: PanelRow {
        property bool on: false
        readonly property bool toggles: true
        signal flip
        Layout.fillWidth: true
        value: on ? "Enabled" : "Disabled"
        valueColor: on ? Theme.accent : Theme.muted
        tick: on
        steps: true
        atStart: !on
        atEnd: on
        onStepped: by => {
            if ((by > 0) !== on)
                flip();
        }
        onActivated: flip()
    }
}
