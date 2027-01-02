import QtQuick
import qs.services
import qs.components
import "../../services/CatalogLogic.js" as Logic

// More themes (ADR 0420 section 3): the community themes' catalog, in a
// card of its own about three quarters of the screen (Launcher.qml);
// the menu keeps its size. A grid of cards, each its 480 px preview, its
// name, its author and a strip of its colours drawn from the palette, so
// a card is whole when its picture is missing; beside it the chosen
// theme: its 1200 px preview, author and repository, licence, whether it
// reads as written or is worn lifted to read, its size, and where it
// comes from. Enter installs it and wears it, with its progress; it is
// then in Themes under Community themes, after Simurvan's own.
//
// Keys (ADR 0255): typing searches (name, artist, colour or tag); the
// arrows choose a card; Enter installs and wears it; Tab goes through
// All, Dark and Light; Ctrl+S changes the sort (most stars, newest,
// name); Esc clears the words, then closes; Backspace with no words goes
// back. Pages come as the choice nears the end; each shows first from
// what is kept on disk (services/Catalog.qml), so it opens at once and
// works offline.
FocusScope {
    id: root
    signal back
    property real avail: 600
    implicitHeight: root.avail

    property int sel: 0
    readonly property var cur: Catalog.entries[root.sel] || null
    readonly property int cols: Logic.columns(grid.width, 250)
    readonly property bool busy: Catalog.job === "installing" || Catalog.job === "wearing"

    function focusField() {
        field.input.forceActiveFocus();
    }
    function choose(i) {
        const n = Catalog.entries.length;
        if (n === 0)
            return;
        root.sel = Math.max(0, Math.min(n - 1, i));
        grid.positionViewAtIndex(root.sel, GridView.Contain);
        if (Logic.wantsMore(root.sel, n, Catalog.total, root.cols))
            Catalog.more();
    }
    function wear() {
        if (root.cur && !root.busy)
            Catalog.install(root.cur.slug, root.cur.installed || "");
    }
    function ask() {
        root.sel = 0;
        grid.positionViewAtBeginning();
        Catalog.ask(field.text, Catalog.mode, Catalog.sort);
    }

    // The words asked before, back in the field the page opens with, so
    // the cards shown and the words shown agree (Greptile on #520).
    Component.onCompleted: {
        if (Catalog.query !== "")
            field.text = Catalog.query;
        Catalog.open();
    }
    onCurChanged: if (root.cur)
        Catalog.preview(root.cur.slug)

    Keys.onPressed: event => {
        const k = event.key;
        // Ctrl+Tab and Ctrl+1 to Ctrl+4 are the menu's tabs: left to the
        // card (Launcher.qml pageTabKey), before Tab's filter (Greptile
        // on #520).
        if ((event.modifiers & Qt.ControlModifier) && (k === Qt.Key_Tab || k === Qt.Key_Backtab || (k >= Qt.Key_1 && k <= Qt.Key_9)))
            return;
        Ui.key(event);
        const n = Catalog.entries.length;
        const fwd = (k === Qt.Key_Right) !== Ui.rightToLeft;
        let to = -1;
        if (k === Qt.Key_Left || k === Qt.Key_Right)
            to = Logic.move(root.sel, n, root.cols, fwd ? "right" : "left");
        else if (k === Qt.Key_Up)
            to = Logic.move(root.sel, n, root.cols, "up");
        else if (k === Qt.Key_Down)
            to = Logic.move(root.sel, n, root.cols, "down");
        else if (k === Qt.Key_PageUp)
            to = Logic.move(root.sel, n, root.cols, "pageup");
        else if (k === Qt.Key_PageDown)
            to = Logic.move(root.sel, n, root.cols, "pagedown");
        else if (k === Qt.Key_Return || k === Qt.Key_Enter)
            root.wear();
        else if (k === Qt.Key_Tab || k === Qt.Key_Backtab) {
            Catalog.ask(field.text, Logic.nextMode(Catalog.mode, k === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier) ? -1 : 1), Catalog.sort);
            root.sel = 0;
        } else if (k === Qt.Key_S && (event.modifiers & Qt.ControlModifier)) {
            Catalog.ask(field.text, Catalog.mode, Logic.nextSort(Catalog.sort));
            root.sel = 0;
        } else if (k === Qt.Key_Escape) {
            if (field.text !== "")
                field.text = "";
            else
                Ui.launcherOpen = false;
        } else if (k === Qt.Key_Backspace && field.text === "")
            root.back();
        else
            return;
        if (to >= 0) {
            Ui.keysShown = true;
            root.choose(to);
        }
        event.accepted = true;
    }

    // ---- The head: Back and the name, the filter and the sort.
    PageHeader {
        id: head
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        title: "More themes"
        showBack: true
        onBack: root.back()
        Segmented {
            width: 240
            label: "Dark or light"
            takesFocus: false
            options: Logic.modes
            current: Catalog.mode
            onChosen: id => {
                Catalog.ask(field.text, id, Catalog.sort);
                root.sel = 0;
            }
        }
        Pill {
            implicitHeight: 32
            fill: Theme.raised
            label: Logic.labelOf(Logic.sorts, Catalog.sort)
            onClicked: {
                Catalog.ask(field.text, Catalog.mode, Logic.nextSort(Catalog.sort));
                root.sel = 0;
            }
            Label {
                text: Logic.labelOf(Logic.sorts, Catalog.sort)
                small: true
            }
        }
    }

    Rectangle {
        id: pill
        anchors.top: head.bottom
        anchors.topMargin: 12
        anchors.left: parent.left
        width: grid.width
        height: 42
        radius: Math.min(height / 2, Theme.radiusPill)
        color: Theme.raised
        Icon {
            id: lens
            anchors.left: parent.left
            anchors.leftMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            name: "search"
            size: 17
            weight: 2
            color: Theme.accent
        }
        Field {
            id: field
            anchors.left: lens.right
            anchors.leftMargin: 2
            anchors.right: count.left
            anchors.verticalCenter: parent.verticalCenter
            placeholder: "Search by name, artist, colour or tag"
            plain: true
            forwardKeys: [root]
            onTextChanged: root.ask()
            onAccepted: root.wear()
        }
        Label {
            id: count
            anchors.right: parent.right
            anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            text: Catalog.loaded ? String(Catalog.total) : ""
            font.features: {
                "tnum": 1
            }
            small: true
            color: Theme.muted
        }
    }

    // ---- The grid of cards.
    GridView {
        id: grid
        objectName: "catalogGrid"
        anchors.left: parent.left
        anchors.top: pill.bottom
        anchors.topMargin: 14
        anchors.bottom: foot.top
        anchors.bottomMargin: 8
        width: Math.round(parent.width * 0.6)
        clip: true
        cellWidth: Math.floor(width / root.cols)
        cellHeight: Math.round(cellWidth * 9 / 16) + 62
        model: Catalog.entries
        currentIndex: root.sel
        boundsBehavior: Flickable.StopAtBounds
        cacheBuffer: cellHeight * 2
        reuseItems: true
        onAtYEndChanged: if (atYEnd)
            Catalog.more()
        delegate: Item {
            id: cell
            required property var modelData
            required property int index
            readonly property bool chosen: root.sel === cell.index
            width: grid.cellWidth
            height: grid.cellHeight
            Accessible.role: Accessible.Button
            Accessible.name: cell.modelData.title
            Accessible.selected: cell.chosen
            Accessible.onPressAction: root.choose(cell.index)
            Rectangle {
                id: face
                anchors.fill: parent
                anchors.margins: 6
                radius: Theme.radiusInner
                color: Theme.raised
                border.width: cell.chosen ? 2 : 0
                border.color: Theme.accent
                clip: true
                // The palette, under the picture: whole when it fails.
                Row {
                    id: palette
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: shot.height
                    Repeater {
                        model: Logic.strip(cell.modelData.colors)
                        Rectangle {
                            required property var modelData
                            width: palette.width / Math.max(1, Logic.strip(cell.modelData.colors).length)
                            height: palette.height
                            color: modelData
                        }
                    }
                }
                Image {
                    id: shot
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: Math.round(width * 9 / 16)
                    source: cell.modelData.thumb ? "file://" + cell.modelData.thumb : ""
                    sourceSize.width: 480
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                    visible: status === Image.Ready
                }
                Row {
                    id: strip
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: shot.bottom
                    height: 5
                    Repeater {
                        model: Logic.strip(cell.modelData.colors)
                        Rectangle {
                            required property var modelData
                            width: strip.width / Math.max(1, Logic.strip(cell.modelData.colors).length)
                            height: strip.height
                            color: modelData
                        }
                    }
                }
                Column {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: strip.bottom
                    anchors.margins: 10
                    spacing: 1
                    Label {
                        width: parent.width
                        text: cell.modelData.title
                        strong: true
                        elide: Text.ElideRight
                        color: cell.chosen ? Theme.accent : Theme.text
                    }
                    Label {
                        width: parent.width
                        text: cell.modelData.installed ? cell.modelData.artist + " \u00b7 Installed" : cell.modelData.artist
                        small: true
                        elide: Text.ElideRight
                        color: Theme.muted
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        Ui.keysShown = false;
                        root.choose(cell.index);
                        root.focusField();
                    }
                    onDoubleClicked: root.wear()
                }
            }
        }
    }

    // ---- The chosen theme, large.
    Item {
        id: side
        anchors.left: grid.right
        anchors.leftMargin: 20
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: 12
        anchors.bottom: foot.top
        visible: root.cur !== null
        clip: true
        Rectangle {
            id: big
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            // 16:9, but never so tall that the details and the button
            // below it leave the card on a short screen (Greptile on #520).
            height: Math.max(0, Math.min(Math.round(width * 9 / 16), side.height - details.height - details.anchors.topMargin))
            radius: Theme.radiusInner
            color: root.cur && root.cur.colors && root.cur.colors.base ? root.cur.colors.base : Theme.raised
            clip: true
            Image {
                anchors.fill: parent
                readonly property string large: root.cur ? Logic.previewOf(Catalog.previews, root.cur.slug) : ""
                source: large !== "" ? "file://" + large : (root.cur && root.cur.thumb ? "file://" + root.cur.thumb : "")
                sourceSize.width: 1200
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
            }
        }
        Column {
            id: details
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: big.bottom
            anchors.topMargin: 14
            spacing: 6
            Label {
                width: parent.width
                text: root.cur ? root.cur.title : ""
                font.pixelSize: 18
                strong: true
                elide: Text.ElideRight
            }
            // The author, and the theme's repository, a link. Words from
            // the catalog stay plain text (Label).
            Label {
                width: parent.width
                text: root.cur ? "by " + root.cur.artist : ""
                color: Theme.subtext
            }
            Label {
                id: repo
                width: parent.width
                text: root.cur ? root.cur.repo.replace(/^https:\/\//, "") : ""
                small: true
                color: repoMouse.containsMouse && !Ui.keysShown ? Theme.text : Theme.accent
                font.underline: repoMouse.containsMouse && !Ui.keysShown
                Accessible.role: Accessible.Link
                Accessible.name: "The theme's repository"
                MouseArea {
                    id: repoMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: if (root.cur)
                        Qt.openUrlExternally(root.cur.repo)
                }
            }
            Row {
                spacing: 8
                Pill {
                    implicitHeight: 26
                    label: root.cur ? Logic.badgeText(root.cur.badge) : ""
                    visible: root.cur !== null && Logic.badgeText(root.cur.badge) !== ""
                    fill: Theme.accentSoft
                    ink: Theme.text
                    Label {
                        text: root.cur ? Logic.badgeText(root.cur.badge) : ""
                        small: true
                    }
                }
                Pill {
                    implicitHeight: 26
                    label: root.cur ? Logic.sizeText(root.cur.megabytes) : ""
                    visible: root.cur !== null && Logic.sizeText(root.cur.megabytes) !== ""
                    Label {
                        text: root.cur ? Logic.sizeText(root.cur.megabytes) : ""
                        small: true
                    }
                }
                Pill {
                    implicitHeight: 26
                    label: root.cur && root.cur.mode === "light" ? "Light" : "Dark"
                    visible: root.cur !== null && root.cur.mode !== undefined
                    Label {
                        text: root.cur && root.cur.mode === "light" ? "Light" : "Dark"
                        small: true
                    }
                }
            }
            Label {
                width: parent.width
                text: root.cur ? root.cur.license_shown : ""
                small: true
                color: Theme.subtext
            }
            Label {
                width: parent.width
                text: root.cur ? root.cur.source : ""
                small: true
                color: Theme.muted
            }
            Button {
                text: root.cur && root.cur.installed ? "Wear it" : "Install and wear"
                primary: true
                enabled: !root.busy
                // The click takes the keys; the search field gets them
                // back, so typing still searches (Greptile on #520).
                onClicked: {
                    root.wear();
                    root.focusField();
                }
            }
            // Its progress while it installs.
            Rectangle {
                visible: root.busy && Catalog.installing === (root.cur ? root.cur.slug : "")
                width: parent.width
                height: 4
                radius: height / 2
                color: Theme.raised
                Rectangle {
                    width: parent.width * Math.max(0, Catalog.share)
                    height: parent.height
                    radius: height / 2
                    color: Theme.accent
                    Behavior on width {
                        NumberAnimation {
                            duration: Theme.motion
                            easing.type: Theme.curve
                        }
                    }
                }
            }
        }
    }

    // ---- The foot: what happens, offline, or nothing found.
    Item {
        id: foot
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 34
        Hairline {
            anchors.top: parent.top
            width: parent.width
        }
        Label {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 3
            small: true
            color: Catalog.job === "failed" ? Theme.danger : Theme.subtext
            text: {
                const s = Logic.stateText(Catalog.job, Catalog.share, Catalog.worn);
                if (s !== "")
                    return Catalog.job === "failed" && Catalog.failure !== "" ? s + ": " + Catalog.failure : s;
                if (Catalog.unreachable)
                    return "Cannot reach the catalog; nothing is kept yet";
                if (Catalog.loaded && Catalog.total === 0)
                    return "No theme answers \u201c" + field.text.trim() + "\u201d";
                if (Catalog.stale)
                    return "Offline: the themes kept from the last visit";
                return Catalog.loading && !Catalog.loaded ? "Reading the catalog" : "";
            }
        }
    }
}
