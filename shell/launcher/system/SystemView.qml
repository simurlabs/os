import QtQuick
import qs.services
import qs.components
import "SystemLists.js" as Lists

// System, the menu's settings tab (ADR 0340): two columns, rows under
// each other. On the left the six sections; on the right the settings
// of the section chosen, there as soon as the arrow lands on it, each
// with its icon, its name, a word on how it stands now when the shell
// knows it, and a chevron when it opens a page of the menu.
// Keys: Up and Down choose (round at the ends); Right (as drawn) or
// Enter goes into the settings, Left or Backspace comes back out; Enter
// or Space on a setting opens it; Esc closes the menu (ADR 0342). A
// letter searches every setting here and inside the pages, each found
// one shown with the page it lives in.
FocusScope {
    id: root
    signal back
    implicitHeight: col.implicitHeight

    function cap(s) {
        return s ? s.charAt(0).toUpperCase() + s.slice(1) : "";
    }
    readonly property string powerWord: Status.powerProfile === "power-saver" ? "Power saver" : Status.powerProfile === "performance" ? "Performance" : Status.powerProfile === "balanced" ? "Balanced" : ""
    // The theme on the screen: by the hour, the one showing now (as the
    // Themes room has it), else the one chosen (review on #400).
    readonly property string themeInUse: Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme
    readonly property string layoutsWord: Keyboard.layouts.map(l => Keyboard.titleOf(l)).join(", ")
    // Default apps, its own section (ADR 0344): each kind Defaults reads,
    // the app that opens it now its word (none when none); Enter opens
    // the page with that kind's drawer open. The list not read yet (or
    // not at all), the whole page is the one row.
    function kindTile(r) {
        const id = "page:defaults:" + r.kind;
        return {
            id: id,
            title: r.title,
            words: "default app apps open with " + r.kind,
            icon: r.icon,
            note: r.default ? r.default.name : ""
        };
    }
    readonly property var defaultsTiles: Defaults.rows.length > 0 ? Defaults.rows.map(r => root.kindTile(r)) : [
        {
            id: "menu:defaults",
            title: "Default apps",
            words: "default app apps browser terminal editor files mail",
            icon: "app-window",
            note: ""
        }
    ]

    // Each section and its settings: what a setting opens (an action of
    // the menu, or `page:` a page inside the card), its title, its icon
    // and its word now.
    readonly property var sections: [
        {
            title: "Connect",
            icon: "wifi",
            tiles: [
                {
                    id: "panel:wifi",
                    title: "Wi-Fi",
                    icon: "wifi",
                    note: Status.wifiSsid !== "" ? Status.wifiSsid : ""
                },
                {
                    id: "panel:bluetooth",
                    title: "Bluetooth",
                    icon: "bluetooth",
                    note: ""
                },
                {
                    id: "panel:sound",
                    title: "Sound",
                    icon: "volume",
                    note: ""
                },
                {
                    id: "panel:display",
                    title: "Display",
                    icon: "sun",
                    note: ""
                }
            ]
        },
        {
            title: "Look",
            icon: "brush",
            tiles: [
                {
                    id: "page:bar",
                    title: "Bar",
                    words: "panel edge top bottom left right icons order",
                    icon: "layout-grid",
                    note: root.cap(Ui.barEdge)
                },
                {
                    id: "menu:appearance",
                    title: "Appearance",
                    icon: "brush",
                    note: ""
                },
                {
                    // ADR 0371: a switch, flipped where it stands.
                    id: "toggle:glass",
                    title: "Glass",
                    words: "glass blur frosted transparent translucent see through effects",
                    icon: "layers",
                    note: !Appearance.glassHere ? "Needs a GPU" : Appearance.glass ? "On" : "Off"
                },
                {
                    id: "toggle:rounded",
                    title: "Rounded corners",
                    words: "rounded corners round radius rounding windows",
                    icon: "app-window",
                    note: Appearance.choice.rounded === true ? "On" : "Off"
                },
                {
                    id: "shell:themes",
                    title: "Themes",
                    icon: "sun-moon",
                    note: root.cap(root.themeInUse)
                },
                {
                    id: "page:fonts",
                    title: "Fonts",
                    words: "font typeface interface text letters",
                    icon: "type",
                    note: Fonts.sans
                },
                {
                    // ADR 0370: the workspace's window layout and the rest.
                    id: "page:layouts",
                    title: "Layouts",
                    words: "layout layouts window tiling tile main master scroll scrolling stack monocle float dialogs",
                    icon: "layout-tile",
                    note: Layouts.title(Layouts.current)
                }
            ]
        },
        {
            title: "Input",
            icon: "keyboard",
            tiles: [
                {
                    id: "menu:keyboard",
                    title: "Keyboard",
                    icon: "languages",
                    note: root.layoutsWord
                },
                {
                    id: "page:pointer",
                    title: Pointer.touchpad ? "Touchpad" : "Mouse",
                    words: "touchpad mouse pointer tap scroll speed",
                    icon: Pointer.touchpad ? "touchpad" : "mouse",
                    note: Pointer.loaded && Pointer.touchpad && Pointer.tapToClick ? "Tap to click" : ""
                },
                {
                    id: "panel:keys",
                    title: "Shortcuts",
                    icon: "keyboard",
                    note: ""
                }
            ]
        },
        {
            title: "Default apps",
            icon: "app-window",
            tiles: root.defaultsTiles
        },
        {
            title: "Every day",
            icon: "sun",
            tiles: [
                {
                    id: "panel:battery",
                    title: "Power",
                    icon: "zap",
                    note: root.powerWord
                },
                {
                    id: "panel:notifications",
                    title: "Notifications",
                    icon: "bell",
                    note: Status.dnd === true ? "Do not disturb" : ""
                },
                {
                    id: "panel:time",
                    title: "Date and time",
                    icon: "globe",
                    note: ""
                },
                {
                    id: "page:syslist:security",
                    title: "Security",
                    words: "password fingerprint lock login",
                    icon: "lock",
                    note: "Password"
                }
            ]
        },
        {
            title: "Care",
            icon: "heart",
            tiles: [
                {
                    id: "page:syslist:updates",
                    title: "Updates",
                    words: "update upgrade firmware earlier rollback snapshot",
                    icon: "download",
                    note: ""
                },
                {
                    id: "panel:about",
                    title: "About",
                    icon: "info",
                    note: ""
                },
                {
                    id: "page:syslist:fix",
                    title: "Fix a problem",
                    words: "restart repair fix health check broken",
                    icon: "refresh",
                    note: "Restart a part"
                }
            ]
        }
    ]

    // The section chosen, and the setting chosen in it: -1 while the keys
    // are on the sections.
    property int sec: 0
    property int pick: -1
    // Words in the search: every setting found, here and in the pages.
    readonly property string words: field.text.trim()
    readonly property var found: Lists.find(root.words, root.sections, Menu.items)
    property int foundAt: 0
    onWordsChanged: root.foundAt = 0
    // The row the keys are on, in sight on a short screen: the card's
    // page scrolls (review on #400).
    onAtChanged: Qt.callLater(root.reveal)
    onSecChanged: Qt.callLater(root.reveal)
    function reveal() {
        const row = root.at >= 0 ? setRows.itemAt(root.at) : secRows.itemAt(root.sec);
        let view = root.parent;
        while (view && view.contentY === undefined)
            view = view.parent;
        if (!row || !view)
            return;
        const p = row.mapToItem(view.contentItem, 0, 0);
        // The first row brings the search back into sight with it.
        const first = root.at >= 0 ? root.at === 0 : root.sec === 0;
        if (p.y < view.contentY)
            view.contentY = first ? 0 : Math.max(0, p.y - 8);
        else if (p.y + row.height > view.contentY + view.height)
            view.contentY = p.y + row.height - view.height + 8;
    }
    readonly property var shown: root.words !== "" ? root.found : root.sections[root.sec].tiles
    readonly property int at: root.words !== "" ? root.foundAt : root.pick

    // The Touchpad tile's name and its live word (ADR 0344).
    // and the kinds of Default apps with their apps (ADR 0344). Back from
    // a page System opened, the keys are where they were.
    Component.onCompleted: {
        Pointer.refresh();
        Defaults.load();
        if (Ui.systemSec >= 0 && Ui.systemSec < root.sections.length) {
            root.sec = Ui.systemSec;
            root.pick = Math.min(Ui.systemPick, root.sections[Ui.systemSec].tiles.length - 1);
        }
        Ui.systemSec = -1;
        Ui.systemPick = -1;
    }

    function opensPage(id) {
        return id.startsWith("page:") || id.startsWith("menu:");
    }
    // A page of the menu opens inside the card, on the System tab, so
    // back from it is System (review on #400); anything else is the
    // menu's action.
    function open(id) {
        if (id.startsWith("page:") || id.startsWith("menu:")) {
            Ui.menuFrom = "settings";
            if (root.words === "") {
                Ui.systemSec = root.sec;
                Ui.systemPick = root.pick;
            }
            if (id.startsWith("page:defaults:")) {
                // A kind: the page, its drawer open (ADR 0344).
                Ui.defaultsKind = id.slice(14);
                Ui.menuPage = "defaults";
            } else
                Ui.menuPage = id.slice(5);
        } else if (id === "toggle:glass" || id === "toggle:rounded")
            // Appearance's switches flip here, the menu kept open (ADR 0371).
            LiveSettings.flip(id.slice(7));
        else
            Menu.openId(id);
    }
    function chooseSection(i) {
        root.sec = i;
        root.pick = -1;
    }
    function focusField() {
        field.input.forceActiveFocus();
    }

    // Every key of the page, from the columns and from the search.
    function keys(event, fromField) {
        Ui.keysShown = true;
        const k = event.key;
        const searching = root.words !== "";
        // As drawn: in a right-to-left menu the settings are on the left.
        const into = Ui.rightToLeft ? Qt.Key_Left : Qt.Key_Right;
        const out = Ui.rightToLeft ? Qt.Key_Right : Qt.Key_Left;
        const enter = k === Qt.Key_Return || k === Qt.Key_Enter;
        if (k === Qt.Key_Escape) {
            Ui.launcherOpen = false;
        } else if (searching) {
            const n = root.found.length;
            if (k === Qt.Key_Down && n > 0)
                root.foundAt = (root.foundAt + 1) % n;
            else if (k === Qt.Key_Up && n > 0)
                root.foundAt = (root.foundAt - 1 + n) % n;
            else if (enter && n > 0)
                root.open(root.found[root.foundAt].id);
            else
                return;
        } else if (k === Qt.Key_Down || k === Qt.Key_Up) {
            const d = k === Qt.Key_Down ? 1 : -1;
            if (root.pick < 0)
                root.sec = (root.sec + d + root.sections.length) % root.sections.length;
            else {
                const n = root.sections[root.sec].tiles.length;
                root.pick = (root.pick + d + n) % n;
            }
        } else if (k === into || ((enter || k === Qt.Key_Space) && root.pick < 0)) {
            // On a section, Enter and Space go into it as Right does
            // (review on #400).
            if (root.pick < 0)
                root.pick = 0;
            else if (k === into && root.opensPage(root.shown[root.pick].id))
                root.open(root.shown[root.pick].id);
        } else if ((enter || k === Qt.Key_Space) && root.pick >= 0) {
            // Space as Enter, from the empty search too: no words to type
            // a space into (review on #400).
            root.open(root.shown[root.pick].id);
        } else if (k === out && root.pick >= 0) {
            root.pick = -1;
        } else if (k === Qt.Key_Backspace && field.text === "") {
            if (root.pick >= 0)
                root.pick = -1;
            else
                root.back();
        } else
            return;
        event.accepted = true;
    }
    Keys.onPressed: event => {
        Ui.key(event);
        root.keys(event, false);
        // A key that types goes to the search.
        if (!event.accepted && event.text !== "" && event.text.charCodeAt(0) > 32 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
            root.focusField();
            field.input.insert(field.input.cursorPosition, event.text);
            event.accepted = true;
        }
    }

    Column {
        id: col
        width: parent.width
        spacing: 14
        readonly property real paneWidth: Math.min(720, col.width)
        Field {
            id: field
            width: col.paneWidth
            anchors.horizontalCenter: parent.horizontalCenter
            placeholder: "Search settings"
            forwardKeys: [fieldKeys]
        }
        // The search's keys, before it edits: the arrows, Enter and Esc.
        Item {
            id: fieldKeys
            Keys.onPressed: event => {
                Ui.key(event);
                root.keys(event, true);
            }
        }
        Row {
            id: panes
            width: col.paneWidth
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 14
            LayoutMirroring.enabled: Ui.rightToLeft
            LayoutMirroring.childrenInherit: true
            // The sections, hidden while the search shows what it found.
            Column {
                id: secCol
                visible: root.words === ""
                width: 220
                spacing: 2
                Repeater {
                    id: secRows
                    model: root.sections
                    SystemRow {
                        required property var modelData
                        required property int index
                        width: secCol.width
                        icon: modelData.icon
                        title: modelData.title
                        chosen: root.sec === index
                        // Lit while the keys are on the sections.
                        lit: root.sec === index && root.pick < 0 && Ui.keysShown
                        chevron: root.sec === index
                        onClicked: root.chooseSection(index)
                    }
                }
            }
            Rectangle {
                visible: secCol.visible
                width: 1
                height: Math.max(secCol.height, setCol.height)
                color: Theme.border
            }
            Column {
                id: setCol
                width: secCol.visible ? panes.width - secCol.width - 1 - 2 * panes.spacing : panes.width
                spacing: 2
                Repeater {
                    id: setRows
                    model: root.shown
                    SystemRow {
                        required property var modelData
                        required property int index
                        width: setCol.width
                        icon: modelData.icon
                        title: modelData.title
                        path: modelData.path || ""
                        note: modelData.note
                        chevron: root.opensPage(modelData.id)
                        chosen: root.at === index
                        lit: root.at === index && (Ui.keysShown || root.words !== "")
                        // The row clicked is the one Back returns to
                        // (review on #403).
                        onClicked: {
                            if (root.words === "")
                                root.pick = index;
                            root.open(modelData.id);
                        }
                    }
                }
                Label {
                    visible: root.words !== "" && root.found.length === 0
                    leftPadding: 16
                    topPadding: 10
                    text: "No setting is called that"
                    color: Theme.muted
                }
            }
        }
    }
}
