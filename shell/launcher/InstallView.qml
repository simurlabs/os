import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Install, inside the Simurvan menu (ADR 0234): languages, browsers and
// apps to add or remove with one tap. The sections on the left with how
// many of each are installed, the apps of the one chosen on the right,
// each a tile with its letters, its name, one line on what it is, its size
// and one button. One job at a time; its own words show under the list
// while it runs, then how it ended. The list, the sizes and the work are
// `simurvan apps` (services/Installs.qml).
//
// Keys: Up and Down choose an app, Left and Right a section, Enter or
// Space installs or removes the app chosen, Esc goes back; Tab walks Back
// and each app's button, then the menu's tabs (ADR 0255). The app chosen
// wears the accent ring while the page has the keys.
FocusScope {
    id: root
    implicitHeight: col.implicitHeight
    signal back

    // The section to open on ("languages" from "install:languages").
    property string section: ""
    readonly property string current: root.section !== "" ? root.section
        : (Installs.sections.length > 0 ? Installs.sections[0].id : "")
    readonly property var rows: Installs.inSection(root.current)
    property int sel: 0
    onCurrentChanged: sel = 0

    function sectionIndex() {
        for (let i = 0; i < Installs.sections.length; i++)
            if (Installs.sections[i].id === root.current) return i;
        return -1;
    }
    function moveSection(d) {
        const i = root.sectionIndex() + d;
        if (i >= 0 && i < Installs.sections.length) root.section = Installs.sections[i].id;
    }
    function act(app) {
        if (!app || Installs.job !== null) return;
        if (app.installed) Installs.remove(app.id);
        else Installs.add(app.id);
    }
    // A tile's letters: the app's own mark, else its first letters.
    function mark(app) {
        if (app.mark) return app.mark;
        const w = app.title.split(/\s+/).filter(x => x !== "and" && x !== "");
        return w.length > 1 ? (w[0][0] + w[1][0]).toUpperCase() : app.title.slice(0, 2);
    }

    // Tab from the page itself walks into its controls (Back, each app's
    // button), Shift+Tab out to the menu's tabs: the window alone would
    // start again from its first control (ADR 0255).
    function walk(event) {
        if ((event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab) || (event.modifiers & (Qt.ControlModifier | Qt.AltModifier)) || root.Window.activeFocusItem !== root)
            return false;
        const next = root.nextItemInFocusChain(event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier));
        if (next) next.forceActiveFocus();
        event.accepted = true;
        return true;
    }
    // Up and Down while an app's button has the keys: the keys follow
    // the choice to the next app's button, in this same key press. The
    // list makes the rows coming into view at its next layout (the next
    // frame), so a key pressed before it, as soon as the page opens,
    // would find no row there: lay the list out now.
    function choose(i) {
        const onButton = root.Window.activeFocusItem?.isRowAction === true;
        root.sel = i;
        list.forceLayout();
        list.positionViewAtIndex(i, ListView.Contain);
        if (onButton)
            list.itemAtIndex(i).button.forceActiveFocus();
    }
    Keys.onPressed: event => {
        Ui.keysShown = true;
        if (root.walk(event)) return;
        if (event.key === Qt.Key_Escape) { root.back(); event.accepted = true; }
        else if (event.key === Qt.Key_Down) { root.choose(Math.min(root.sel + 1, root.rows.length - 1)); event.accepted = true; }
        else if (event.key === Qt.Key_Up) { root.choose(Math.max(root.sel - 1, 0)); event.accepted = true; }
        else if (event.key === Qt.Key_Left) { root.moveSection(-1); event.accepted = true; }
        else if (event.key === Qt.Key_Right) { root.moveSection(1); event.accepted = true; }
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) { root.act(root.rows[root.sel]); event.accepted = true; }
    }

    Component.onCompleted: Installs.refresh()

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 12

        // Back to the menu, the title, what it is for.
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            IconButton { name: "chevron-left"; size: 18; label: "Back to the menu"; tabStop: true; onClicked: root.back() }
            Label { text: "Install"; font.pixelSize: 16; strong: true }
            Label { text: "languages, browsers and apps, one tap each"; small: true; color: Theme.muted; Layout.fillWidth: true; elide: Text.ElideRight }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 370 // six rows, never one cut in half
            spacing: 12

            // The sections, each with how many of its apps are installed.
            Column {
                Layout.preferredWidth: 176
                Layout.fillHeight: true
                spacing: 2
                Repeater {
                    model: Installs.sections
                    Rectangle {
                        id: tab
                        required property var modelData
                        readonly property bool on: modelData.id === root.current
                        width: 176
                        height: 42
                        radius: Theme.radiusSmall
                        color: on ? Theme.raised : tabMouse.containsMouse ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5) : "transparent"
                        Behavior on color { ColorAnimation { duration: Theme.motion / 2 } }
                        Accessible.role: Accessible.PageTab
                        Accessible.name: modelData.title
                        Accessible.onPressAction: root.section = modelData.id
                        Icon {
                            x: 10
                            anchors.verticalCenter: parent.verticalCenter
                            name: tab.modelData.icon
                            size: 18
                            color: tab.on ? Theme.accent : Theme.subtext
                        }
                        Label {
                            x: 38
                            width: parent.width - 38 - 30
                            anchors.verticalCenter: parent.verticalCenter
                            text: tab.modelData.title
                            strong: tab.on
                            elide: Text.ElideRight
                        }
                        Label {
                            anchors.right: parent.right
                            anchors.rightMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            readonly property int n: Installs.count(tab.modelData.id)
                            visible: n > 0
                            text: String(n)
                            small: true
                            color: Theme.muted
                        }
                        MouseArea {
                            id: tabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            onClicked: { root.section = tab.modelData.id; root.forceActiveFocus(); }
                        }
                    }
                }
            }

            // The apps of the section chosen.
            ListView {
                id: list
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 2
                model: root.rows
                boundsBehavior: Flickable.StopAtBounds
                // Up and Down from an app's button are the page's (choose),
                // never the list's own.
                keyNavigationEnabled: false
                delegate: Rectangle {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool chosen: index === root.sel
                    readonly property bool busy: Installs.job !== null && Installs.job.id === modelData.id
                    readonly property alias button: action
                    width: ListView.view.width
                    height: 60
                    radius: Theme.radiusSmall
                    color: chosen ? Theme.raised : rowMouse.containsMouse ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5) : "transparent"
                    Behavior on color { ColorAnimation { duration: Theme.motion / 2 } }
                    Accessible.role: Accessible.ListItem
                    Accessible.name: modelData.title + ", " + modelData.about + (modelData.installed ? ", installed" : "")

                    // The keyboard's ring on the app chosen, while the page
                    // itself has the keys (a button keeps its own).
                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        color: "transparent"
                        border.color: Theme.accent
                        border.width: 2
                        visible: row.chosen && Ui.keysShown && root.Window.activeFocusItem === root
                    }
                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: { root.sel = row.index; root.forceActiveFocus(); }
                    }

                    // Its tile: its letters on its section's soft accent.
                    Rectangle {
                        id: tile
                        x: 10
                        anchors.verticalCenter: parent.verticalCenter
                        width: 38
                        height: 38
                        radius: Theme.radiusSmall
                        color: row.modelData.installed ? Theme.accentSoft : Theme.raised
                        border.color: row.chosen ? Theme.border : "transparent"
                        border.width: Theme.borderWidth
                        Text {
                            anchors.centerIn: parent
                            text: root.mark(row.modelData)
                            color: row.modelData.installed ? Theme.accent : Theme.text
                            font.family: Theme.font
                            font.pixelSize: text.length > 2 ? 12 : 15
                            font.weight: Font.DemiBold
                        }
                    }

                    Column {
                        anchors.left: tile.right
                        anchors.leftMargin: 12
                        anchors.right: action.left
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 3
                        Label {
                            width: parent.width
                            text: row.modelData.title
                            font.pixelSize: 15
                            strong: true
                            elide: Text.ElideRight
                        }
                        Label {
                            width: parent.width
                            text: row.modelData.installed ? "Installed · " + row.modelData.about
                                : row.modelData.size !== "" ? row.modelData.size + " · " + row.modelData.about
                                : row.modelData.about
                            small: true
                            color: Theme.muted
                            elide: Text.ElideRight
                        }
                    }

                    // One button: Install, Remove, or the work going on.
                    Button {
                        id: action
                        width: 104
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.busy ? (Installs.job.verb === "add" ? "Installing" : "Removing")
                            : row.modelData.installed ? "Remove" : "Install"
                        // The accent only on the app chosen, so a list of
                        // buttons never shouts; the rest are quiet.
                        primary: row.chosen && !row.modelData.installed && !row.busy
                        icon: row.busy || row.modelData.installed ? "" : "plus"
                        enabled: Installs.job === null
                        opacity: enabled || row.busy ? 1 : 0.5
                        readonly property bool isRowAction: true
                        onActiveFocusChanged: if (activeFocus) root.sel = row.index
                        onClicked: { root.sel = row.index; root.act(row.modelData); }
                    }
                }

                Label {
                    anchors.centerIn: parent
                    visible: root.rows.length === 0
                    text: Installs.loaded ? "Nothing here yet" : "Reading the list"
                    color: Theme.muted
                }
            }
        }

        // The job: a line that moves while it runs, its own words, then how
        // it ended.
        Item {
            Layout.fillWidth: true
            implicitHeight: 34
            visible: Installs.job !== null || Installs.done !== ""
            Rectangle {
                id: track
                width: parent.width
                height: 2
                color: Theme.raised
                visible: Installs.job !== null
                clip: true
                Rectangle {
                    id: runner
                    width: parent.width * 0.28
                    height: 2
                    color: Theme.accent
                    x: Theme.reducedMotion ? (parent.width - width) / 2 : 0
                    SequentialAnimation on x {
                        running: Installs.job !== null && !Theme.reducedMotion
                        loops: Animation.Infinite
                        NumberAnimation { from: -runner.width; to: track.width; duration: 1400; easing.type: Easing.InOutQuad }
                    }
                }
            }
            Row {
                y: 10
                spacing: 8
                width: parent.width
                Icon {
                    visible: Installs.job === null
                    name: Installs.failed ? "x" : "check"
                    size: 16
                    color: Installs.failed ? Theme.danger : Theme.success
                }
                Label {
                    width: parent.width - 24
                    text: Installs.job !== null ? Installs.line : Installs.done
                    small: true
                    color: Installs.job !== null ? Theme.subtext : Installs.failed ? Theme.danger : Theme.text
                    elide: Text.ElideRight
                }
            }
        }
    }
}
