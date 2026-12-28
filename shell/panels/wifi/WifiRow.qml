import QtQuick
import qs.services
import qs.components
import "../../services/WifiRows.js" as WifiRows

// One Wi-Fi network (ADR 0204): its number (1 to 9 join from anywhere on
// the page), its signal, its name and one quiet word. It answers like every
// row (Feel, ADR 0200): a fill when chosen, a running line while it joins,
// red while a second Delete would forget it. Enter joins: saved and open
// networks at once, others ask for the password on the Wi-Fi page.
FocusScope {
    id: row
    property var net
    property int number: 0
    // The group this row opens, said above it: Saved, In range (ADR 0211).
    property string heading: ""
    property string headingNote: ""
    readonly property bool selected: activeFocus
    readonly property bool busy: net && Status.wifiBusy === net.ssid
    // ADR 0331: the network in use asks for a sign-in
    // first; the row says "Sign in" in the accent where its check stands.
    readonly property bool signIn: !!net && !!net.active && Portal.needsSignIn
    // Forget waits for a second Delete within three seconds. The page keeps
    // which network is armed (ADR 0304): the live signal makes the rows
    // again, and a row made again must still be armed.
    property bool armed: false
    signal arm
    signal disarm
    implicitHeight: body.height + (row.heading !== "" ? head.height : 0)
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: net ? net.ssid : ""
    // Review of #343: the check says "in use" to the eye; say it aloud too,
    // and what is happening when the row is busy or about to forget.
    Accessible.description: net ? ((row.armed ? "Delete again to forget, " : row.busy ? "Connecting, " : net.active ? "In use, " : "") + net.signal + " percent, " + (net.known ? "saved" : Format.security(net))) : ""

    function connect() {
        if (row.signIn) {
            Portal.open();
            return;
        }
        if (!net || net.active)
            return;
        // Saved and open networks connect at once. WEP needs no prompt:
        // simurvan refuses it with a clear reason, said on the summary.
        // A password or enterprise network asks right on this page.
        if (net.known || ["open", "wep"].includes(net.security)) {
            row.asked(net.ssid);
            Status.connect(net.ssid);
        } else {
            Ui.wifiEnterprise = net.security === "enterprise";
            Ui.wifiTarget = net.ssid;
        }
    }
    // The page's 1 to 9 call this.
    signal activated
    // The network this row asked to join, for the page to say when it did.
    signal asked(string ssid)
    onActivated: connect()

    Keys.onPressed: event => {
        Ui.key(event);
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            row.connect();
            event.accepted = true;
        } else if ((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && net.known) {
            if (row.armed) {
                row.disarm();
                Status.forget(net.ssid);
            } else {
                row.arm();
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && row.armed) {
            row.disarm();
            event.accepted = true;
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right)
            event.accepted = true;
    }

    SectionTitle {
        id: head
        width: parent.width
        visible: row.heading !== ""
        text: row.heading
        note: row.headingNote
    }
    // The row itself, under its heading.
    Item {
        id: body
        width: parent.width
        height: 40
        anchors.bottom: parent.bottom
        Feel {
            selected: row.selected
            busy: row.busy
            armed: row.armed
            ring: true
        }
        Label {
            id: num
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            // Its number only once the keyboard is in use (ADR 0208).
            visible: Ui.keysShown
            width: visible ? 14 : 0
            text: row.number > 0 && row.number < 10 ? String(row.number) : ""
            small: true
            font.family: Theme.font
            font.features: { "tnum": 1 }
            color: row.selected ? Theme.accent : Theme.muted
        }
        // The bar's own Wi-Fi fan, filled to the network's signal (ADR 0279).
        WifiIcon {
            id: bars
            anchors.left: num.right
            anchors.leftMargin: num.visible ? 6 : 0
            anchors.verticalCenter: parent.verticalCenter
            size: 18
            level: WifiRows.levelOf(row.net ? row.net.signal : 0)
            color: row.selected || (row.net && row.net.active) ? Theme.accent : Theme.text
        }
        Label {
            anchors.left: bars.right
            anchors.leftMargin: 12
            anchors.right: tail.left
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            text: row.net ? row.net.ssid : ""
            font.weight: row.net && row.net.active ? Font.DemiBold : Font.Normal
            color: row.selected || (row.net && row.net.known) ? Theme.text : Theme.subtext
        }
        Label {
            id: tail
            anchors.right: lock.visible ? lock.left : forgetX.visible ? forgetX.left : inUse.visible ? inUse.left : parent.right
            // #352 review: a name never runs beneath the lock, the ✕ or the check.
            anchors.rightMargin: lock.visible || forgetX.visible ? 8 : 0
            anchors.verticalCenter: parent.verticalCenter
            // ADR 0289: words only for what is happening (joining, about to
            // forget); the one in use wears a check, a lock says secured.
            text: row.armed ? "Delete again to forget" : row.busy ? "Connecting…" : row.signIn && !hover.hovered ? "Sign in" : ""
            small: true
            strong: row.signIn && !row.armed && !row.busy
            color: row.armed ? Theme.danger : row.busy || row.signIn ? Theme.accent : (row.selected ? Theme.subtext : Theme.muted)
            MouseArea {
                anchors.fill: parent
                anchors.margins: -6
                enabled: row.signIn
                cursorShape: Qt.PointingHandCursor
                onClicked: Portal.open()
            }
        }
        Icon {
            id: lock
            anchors.right: forgetX.visible ? forgetX.left : inUse.visible ? inUse.left : parent.right
            anchors.rightMargin: forgetX.visible || inUse.visible ? 10 : 0
            anchors.verticalCenter: parent.verticalCenter
            // #348 review: a lock only where the network is known to be
            // secured; a row whose security is not read yet (the live
            // network before the list, ADR 0294) claims nothing.
            visible: row.net && !!row.net.security && row.net.security !== "open" && !row.armed && !row.busy
            name: "lock"
            size: 13
            color: Theme.muted
        }
        Icon {
            id: inUse
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: row.net && row.net.active && !row.armed && !row.busy && !forgetX.visible && !row.signIn
            name: "check"
            size: 15
            color: Theme.accent
        }
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                row.forceActiveFocus();
                row.connect();
            }
        }
        // ADR 0297 (Saman, 2026-12-24): pointing at the saved network in
        // use shows a round ✕ in place of its check; a click forgets it.
        // From the keys, Delete twice, as before.
        HoverHandler {
            id: hover
        }
        IconButton {
            id: forgetX
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: row.net && row.net.active && row.net.known && (hover.hovered && !Ui.keysShown) && !row.busy && !row.armed
            name: "x"
            label: "Forget " + (row.net ? row.net.ssid : "")
            // Saman (2026-12-24): as large as the lock beside it.
            implicitWidth: 15
            implicitHeight: 15
            radius: width / 2
            size: 9
            color: Qt.alpha(Theme.text, 0.10)
            // Saman (2026-12-24): pointed at, a soft white ring.
            border.width: (xHover.hovered && !Ui.keysShown) ? 1 : 0
            border.color: Qt.alpha(Theme.text, 0.45)
            HoverHandler {
                id: xHover
            }
            onClicked: Status.forget(row.net.ssid)
        }
    }
}
