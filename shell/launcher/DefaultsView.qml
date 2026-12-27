import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Default apps, inside the Simurvan menu (ADR 0259; Settings, Default
// apps), as Keyboard is (ADR 0227): the menu's card turns into it, Esc goes
// back. One row a kind (web browser, terminal, text editor, files, mail,
// PDF and documents, images, video, music, archives) with the app that
// opens it now, its icon and name. Enter opens the kind's drawer under it:
// the installed apps that open it, the one in use checked; Enter on one
// chooses it for every file and link of the kind, and for the keys
// (SUPER+Return, Files, browser, editor) and "open in terminal". A kind no
// installed app opens says so and offers Install, searched for the kind
// (ADR 0258). One drawer at a time. The list and the work are `simurvan
// defaults` (services/Defaults.qml); this page runs nothing itself.
//
// Keys (ADR 0255): Up and Down (J, K, Tab) walk the rows and a drawer's
// apps; Enter or Space opens a drawer or chooses; Esc closes the drawer,
// then goes back.
FocusScope {
    id: root
    implicitHeight: col.implicitHeight
    signal back
    // Install, searched for a kind (the Launcher opens its page).
    signal install(string words)

    // The kind whose drawer is open, "" for none.
    property string drawer: ""
    // The kind the keys were on, to come back to when the list is made
    // again.
    property string at: ""
    // Waiting on the first list: never once it failed.
    readonly property bool reading: !Defaults.loaded && Defaults.listFailed === ""

    Component.onCompleted: {
        Defaults.failed = "";
        Defaults.load();
        Qt.callLater(root.refind);
    }

    function toggle(kind) {
        root.drawer = root.drawer === kind ? "" : kind;
        root.at = kind;
        Qt.callLater(() => {
            // Open: the keys on the app in use, else the first.
            const r = root.drawer !== "" ? kinds.itemAt(root.indexOf(root.drawer)) : null;
            if (r && r.firstChoice)
                r.firstChoice().forceActiveFocus();
        });
    }
    // An app of a kind's drawer used: the one in use closes the drawer,
    // unless the kind is split between apps, when using it makes the kind
    // whole; any other is chosen.
    function use(r, id) {
        if (r.default && r.default.id === id && !r.mixed)
            root.toggle(r.kind);
        else
            root.choose(r.kind, id);
    }
    function choose(kind, id) {
        Defaults.set(kind, id);
        root.drawer = "";
        root.at = kind;
        Qt.callLater(root.refind);
    }
    function indexOf(kind) {
        for (let i = 0; i < Defaults.rows.length; i++)
            if (Defaults.rows[i].kind === kind)
                return i;
        return -1;
    }
    // The keys back on the kind they were on (or the first).
    function refind() {
        const i = Math.max(0, root.indexOf(root.at));
        const it = kinds.itemAt(i);
        if (it)
            it.head.forceActiveFocus();
        else if (retryRow.visible)
            retryRow.forceActiveFocus();
        else
            root.forceActiveFocus();
    }
    Connections {
        target: Defaults
        function onKept(kind) {
            const it = kinds.itemAt(root.indexOf(kind));
            if (it)
                it.head.say("Kept");
        }
        function onRowsChanged() {
            if (!root.holds(root.Window.activeFocusItem))
                Qt.callLater(root.refind);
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
    Keys.onPressed: event => {
        const k = event.key;
        Ui.keysShown = true;
        // Esc closes the whole menu (ADR 0342); Backspace goes back one
        // level: the drawer, then the page.
        if (k === Qt.Key_Escape) {
            Ui.launcherOpen = false;
        } else if (k === Qt.Key_Backspace) {
            if (root.drawer !== "") {
                root.drawer = "";
                Qt.callLater(root.refind);
            } else
                root.back();
        } else if (k === Qt.Key_Down || k === Qt.Key_J)
            move(true);
        else if (k === Qt.Key_Up || k === Qt.Key_K)
            move(false);
        else
            return;
        event.accepted = true;
    }

    // The keys the chosen row takes, named for what they do.
    readonly property var hints: {
        const f = root.Window.activeFocusItem;
        const h = [["↑↓", "Choose"]];
        if (f && f.isKind)
            h.push(["Enter", root.drawer === f.kind ? "Close" : "Apps"]);
        else if (f && f.isApp)
            h.push(["Enter", "Use it"]);
        else if (f && f.isInstall)
            h.push(["Enter", "Install one"]);
        else if (f && f.isRetry)
            h.push(["Enter", "Try again"]);
        // Backspace goes back one level, Esc closes the menu (ADR 0342).
        h.push(["Backspace", root.drawer !== "" ? "Close the list" : "Back"], ["Esc", "Close the menu"]);
        return h;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 2

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 2
            title: "Default apps"
            showBack: true
            onBack: root.back()
        }
        Label {
            Layout.fillWidth: true
            Layout.bottomMargin: 8
            horizontalAlignment: Text.AlignLeft
            text: "The app that opens each kind of link and file, and what the keys open."
            small: true
            wrapMode: Text.Wrap
            color: Theme.muted
        }
        Label {
            Layout.fillWidth: true
            visible: root.reading
            horizontalAlignment: Text.AlignLeft
            text: "Reading the apps installed"
            small: true
            color: Theme.muted
        }
        // The list could not be read: why, and the way to read it again.
        Label {
            Layout.fillWidth: true
            visible: Defaults.listFailed !== ""
            horizontalAlignment: Text.AlignLeft
            text: "The apps installed could not be read: " + Defaults.listFailed
            small: true
            wrapMode: Text.Wrap
            color: Theme.danger
        }
        AppRow {
            id: retryRow
            readonly property bool isRetry: true
            Layout.fillWidth: true
            visible: Defaults.listFailed !== ""
            icon: "refresh"
            title: "Try again"
            onActivated: Defaults.load()
        }

        Repeater {
            id: kinds
            model: Defaults.rows
            ColumnLayout {
                id: kindBox
                required property var modelData
                required property int index
                readonly property var r: modelData
                readonly property bool opened: root.drawer === r.kind
                readonly property alias head: head
                Layout.fillWidth: true
                spacing: 2
                function firstChoice() {
                    const n = choices.count;
                    for (let i = 0; i < n; i++) {
                        const c = choices.itemAt(i);
                        if (c && c.current)
                            return c;
                    }
                    return n > 0 ? choices.itemAt(0) : installRow;
                }

                AppRow {
                    id: head
                    readonly property bool isKind: true
                    readonly property string kind: kindBox.r.kind
                    Layout.fillWidth: true
                    icon: kindBox.r.icon
                    title: kindBox.r.title
                    detail: kindBox.r.keys_override ? "Its key opens the app set in your apps.lua" : kindBox.r.mixed ? "Some of these open elsewhere: choose to set them all" : kindBox.r.missing !== "" && kindBox.r.default ? kindBox.r.missing.replace(/\.desktop$/, "") + " is not installed" : ""
                    value: kindBox.r.default ? kindBox.r.default.name : "None installed"
                    valueIcon: kindBox.r.default ? kindBox.r.default.icon : ""
                    valueQuiet: !kindBox.r.default
                    open: kindBox.opened
                    busy: Defaults.busy === kindBox.r.kind
                    onActivated: root.toggle(kindBox.r.kind)
                    onActiveFocusChanged: if (activeFocus)
                        root.at = kindBox.r.kind
                }

                // The drawer: the installed apps that open the kind.
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 28
                    Layout.bottomMargin: 6
                    visible: kindBox.opened
                    spacing: 2
                    Repeater {
                        id: choices
                        model: kindBox.opened ? kindBox.r.candidates : []
                        AppRow {
                            required property var modelData
                            readonly property bool isApp: true
                            Layout.fillWidth: true
                            appIcon: modelData.icon
                            appName: modelData.name
                            title: modelData.name
                            current: !!kindBox.r.default && kindBox.r.default.id === modelData.id
                            onActivated: root.use(kindBox.r, modelData.id)
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: kindBox.r.candidates.length === 0
                        horizontalAlignment: Text.AlignLeft
                        text: "No app installed opens " + kindBox.r.title.toLowerCase() + "."
                        small: true
                        wrapMode: Text.Wrap
                        color: Theme.muted
                    }
                    AppRow {
                        id: installRow
                        readonly property bool isInstall: true
                        Layout.fillWidth: true
                        icon: "plus"
                        title: kindBox.r.candidates.length === 0 ? "Find one to install" : "Find another to install"
                        onActivated: root.install(kindBox.r.install)
                    }
                }
            }
        }

        Label {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: Defaults.failed !== ""
            horizontalAlignment: Text.AlignLeft
            text: Defaults.failed
            small: true
            wrapMode: Text.Wrap
            color: Theme.danger
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 6
            hints: root.hints
        }
    }
}
