import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.services
import qs.components
import "../../services/ProjectLogic.js" as ProjectLogic

// New project (ADR 0187, made fast in ADR 0230): answer first. The folder
// that becomes the project is said large, with what the machine says of
// it (git and its branch, when git last saw a change, the project it
// already is); under it the git folders in your home, newest change first
// (`simurvan project suggest`, read once as the panel opens: bounded in
// depth and time, nothing polls). 1 to 9 pick one while nothing is typed,
// ↑↓ move; words find a folder, a path (~ is home) is that folder, Tab
// completes it (`simurvan project folder`). The name is made from the
// folder and can be changed; a name already taken is said at once. Enter
// adds it (`simurvan project add`, which checks the whole system.toml) and
// opens it on its workspace, p:<name>, a terminal in its folder the first
// time; on a folder that already is a project Enter opens that one.
// SUPER+CTRL+N, the rail's +, or the menu.
FocusScope {
    id: root
    property Item first: folderField.input
    implicitHeight: col.implicitHeight
    readonly property int preferredWidth: 640
    // A sheet keeps its own size (ADR 0274).
    readonly property bool sheet: true
    readonly property string home: Quickshell.env("HOME") || ""

    property var found: []
    property bool scanned: false
    // What `simurvan project folder` said of the path typed.
    property var about: null
    property string error: ""
    property bool busy: false
    property bool named: false      // the name was typed, not made from the folder
    property int sel: 0
    property bool pendingTab: false
    property bool pendingEnter: false
    property real now: Date.now() / 1000

    readonly property string q: folderField.text
    readonly property bool pathTyped: ProjectLogic.isPath(root.q)
    readonly property var list: ProjectLogic.rows(root.found, root.q, root.home)
    readonly property var tgt: ProjectLogic.target(root.q, root.home, root.list, root.sel, root.about)
    readonly property string tgtKey: root.tgt ? root.tgt.path + "|" + (root.tgt.project || "") : ""
    readonly property string problem: root.tgt && !root.tgt.project && root.tgt.folder !== false
        ? ProjectLogic.nameProblem(nameField.text, root.tgt.path, Projects.list, root.home) : ""
    readonly property bool canGo: root.tgt !== null && (root.tgt.project || (root.tgt.folder !== false && root.problem === ""))

    onQChanged: {
        root.sel = 0;
        root.error = "";
        if (root.pathTyped) aboutTimer.restart();
    }
    onTgtKeyChanged: {
        if (root.tgt && root.tgt.project) nameField.text = root.tgt.project;
        else if (!root.named) nameField.text = root.tgt ? ProjectLogic.slug(root.tgt.path) : "";
    }

    function pickRow(f) {
        if (root.q !== "") folderField.text = "";
        // By path: a row's model hands the page a copy of the folder.
        root.sel = Math.max(0, root.found.findIndex(x => x.path === f.path));
        folderField.input.forceActiveFocus();
    }
    function move(d) {
        if (root.list.length < 2) return;
        root.sel = (root.sel + d + root.list.length) % root.list.length;
    }
    function askAbout() {
        if (!root.pathTyped) return;
        if (aboutProc.running) { aboutProc.again = true; return; }
        aboutProc.command = ["simurvan", "project", "folder", "--", ProjectLogic.full(root.q, root.home)];
        aboutProc.running = true;
    }
    function tab() {
        const fresh = root.about && root.about.asked === ProjectLogic.full(root.q, root.home);
        if (!fresh) { root.pendingTab = true; root.askAbout(); return; }
        const t = ProjectLogic.complete(root.q, root.about.next, root.home);
        if (t !== null) { folderField.text = t; folderField.input.cursorPosition = t.length; }
    }
    function go() {
        if (root.busy) return;
        const e = ProjectLogic.enter(root.tgt, nameField.text, Projects.list, root.home);
        if (e.kind === "open") {
            const p = Projects.list.find(x => x.name === e.name);
            Ui.close();
            if (p) Projects.openProject(p);
        } else if (e.kind === "add") {
            root.error = "";
            root.busy = true;
            adder.name = e.name;
            adder.path = e.path;
            adder.command = ["simurvan", "project", "add", "--name=" + e.name, "--", e.path];
            adder.running = true;
        } else if (e.why === "wait") {
            root.pendingEnter = true;
            root.askAbout();
        } else if (e.why === "name") {
            nameField.input.forceActiveFocus();
            nameField.input.selectAll();
        } else {
            folderField.input.forceActiveFocus();
        }
    }

    // Read once, as the panel opens.
    Process {
        id: scan
        command: ["simurvan", "project", "suggest"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                let l = [];
                try { l = JSON.parse(text); } catch (e) { l = []; }
                root.now = Date.now() / 1000;
                root.found = Array.isArray(l) ? l : [];
                root.scanned = true;
            }
        }
        onExited: code => { if (code !== 0) root.scanned = true; }
    }
    Timer { id: aboutTimer; interval: 120; onTriggered: root.askAbout() }
    Process {
        id: aboutProc
        property bool again: false
        stdout: StdioCollector {
            onStreamFinished: {
                let a = null;
                try { a = JSON.parse(text); } catch (e) { a = null; }
                if (a) a.asked = aboutProc.command[aboutProc.command.length - 1];
                root.about = a;
            }
        }
        onExited: {
            if (aboutProc.again) { aboutProc.again = false; root.askAbout(); return; }
            if (!root.about || root.about.asked !== ProjectLogic.full(root.q, root.home)) return;
            if (root.pendingTab) { root.pendingTab = false; root.tab(); }
            if (root.pendingEnter) { root.pendingEnter = false; root.go(); }
        }
    }
    Process {
        id: adder
        property string name: ""
        property string path: ""
        stderr: StdioCollector { id: adderErr }
        onExited: code => {
            root.busy = false;
            if (code === 0) {
                Ui.close();
                // On its workspace at once; the list follows system.toml.
                Projects.openProject({ name: adder.name, path: adder.path });
            } else {
                root.error = ProjectLogic.plainError(adderErr.text, adder.name, adder.path, root.home);
            }
        }
    }

    Connections {
        target: nameField.input
        function onTextEdited() { root.named = nameField.text !== ""; }
    }

    // Sees the folder field's keys before it types them.
    Item {
        id: catcher
        Keys.onPressed: event => {
            Ui.key(event);
            const k = event.key;
            const plain = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
            Ui.keysShown = true;
            if (k >= Qt.Key_1 && k <= Qt.Key_9 && plain && root.q === "") {
                const i = ProjectLogic.digitPick(k - Qt.Key_0, root.q, root.list.length);
                if (i < 0) return;          // no such row: the digit is typed
                root.sel = i;
            } else if (k === Qt.Key_Down && !root.pathTyped && root.list.length > 1) {
                root.move(1);
            } else if (k === Qt.Key_Up && !root.pathTyped && root.list.length > 1) {
                root.move(-1);
            } else if (k === Qt.Key_Tab && root.pathTyped) {
                root.tab();
            } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
                root.go();
            } else if (k === Qt.Key_Escape && root.q !== "") {
                folderField.text = "";
            } else
                return;
            event.accepted = true;
        }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: "New project"
            onBack: Ui.back()
        }

        // ---- Answer first: the folder that becomes the project.
        Rectangle {
            id: headline
            Layout.fillWidth: true
            implicitHeight: Math.max(116, headText.implicitHeight + 40)
            radius: Theme.radiusSmall
            color: Theme.surface
            border.color: Theme.border
            border.width: Theme.borderWidth
            Column {
                id: headText
                anchors.left: parent.left
                anchors.leftMargin: 20
                anchors.right: goButton.left
                anchors.rightMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                spacing: 12
                Label {
                    id: bigText
                    width: parent.width
                    text: root.tgt ? ProjectLogic.shown(root.tgt.path, root.home)
                        : !root.scanned ? "Looking in your home…"
                        : root.q !== "" ? "No git folder has “" + root.q.trim() + "”"
                        : "Type a folder, ~ is your home"
                    font.pixelSize: Math.round(26 * Appearance.textScale)
                    strong: root.tgt !== null
                    color: root.tgt ? Theme.text : Theme.subtext
                    elide: Text.ElideMiddle
                }
                Flow {
                    width: parent.width
                    spacing: 8
                    Repeater {
                        model: ProjectLogic.chips(root.tgt, root.now)
                        Rectangle {
                            id: chip
                            required property var modelData
                            readonly property color ink: modelData.tone === "bad" ? Theme.danger : modelData.tone === "ok" ? Theme.accentInk : Theme.text
                            width: chipRow.implicitWidth + 22
                            height: 34
                            radius: Theme.radiusSmall
                            color: modelData.tone === "ok" ? Theme.accent : modelData.tone === "bad" ? Theme.dangerSoft : Theme.raised
                            Row {
                                id: chipRow
                                anchors.centerIn: parent
                                spacing: 7
                                Icon { anchors.verticalCenter: parent.verticalCenter; name: chip.modelData.icon; size: 22; weight: 2; color: chip.ink }
                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: chip.modelData.text
                                    font.pixelSize: Math.round(14 * Appearance.textScale)
                                    strong: chip.modelData.tone !== ""
                                    color: chip.ink
                                }
                            }
                        }
                    }
                }
            }
            Column {
                id: goButton
                anchors.right: parent.right
                anchors.rightMargin: 18
                anchors.verticalCenter: parent.verticalCenter
                spacing: 8
                visible: root.tgt !== null && root.tgt.folder !== false
                width: visible ? Math.max(goBtn.implicitWidth, goKeys.implicitWidth) : 0
                Button {
                    id: goBtn
                    anchors.right: parent.right
                    text: root.busy ? "Adding…" : ProjectLogic.action(root.tgt, nameField.text)
                    icon: root.tgt && root.tgt.project ? "chevron-right" : "plus"
                    primary: root.canGo
                    label: text
                    onClicked: root.go()
                }
                KeyChord { id: goKeys; anchors.right: parent.right; keys: ["Enter"]; quiet: true; opacity: root.canGo ? 1 : 0 }
            }
        }

        Field {
            id: folderField
            Layout.fillWidth: true
            placeholder: "Find a folder, or type a path"
            forwardKeys: [catcher]
        }

        // ---- The git folders in your home, newest change first.
        ScrollList {
            id: rowsList
            Layout.fillWidth: true
            maxHeight: 5 * 50
            spacing: 2
            visible: root.list.length > 0
            Repeater {
                model: root.list
                Rectangle {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool on: !root.pathTyped && root.sel === index
                    width: rowsList.width
                    height: 48
                    radius: Theme.radiusSmall
                    // ADR 0299: the list's one glass answers the pointer.
                    readonly property bool hovered: rowMouse.containsMouse
                    readonly property point pointer: Qt.point(rowMouse.mouseX, rowMouse.mouseY)
                    onHoveredChanged: if (hovered)
                        rowsList.glideTo(row)
                    else
                        rowsList.glideAway(row)
                    color: on ? Theme.accentSoft : "transparent"
                    onOnChanged: if (on) Qt.callLater(() => rowsList.reveal(row))
                    Accessible.role: Accessible.Button
                    Accessible.name: ProjectLogic.base(modelData.path) + (modelData.project ? ", project " + modelData.project : "")
                    Text {
                        id: mark
                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        width: 12
                        text: root.q === "" && row.index < 9 ? String(row.index + 1) : ""
                        font.family: Theme.font
                        font.features: { "tnum": 1 }
                        font.pixelSize: Math.round(13 * Appearance.textScale)
                        color: row.on ? Theme.accent : Theme.muted
                    }
                    Icon {
                        id: rowIcon
                        anchors.left: mark.right
                        anchors.leftMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        name: row.modelData.project ? "check" : "git-branch"
                        size: 22
                        weight: 2
                        color: row.modelData.project ? Theme.accent : Theme.subtext
                    }
                    Label {
                        id: rowName
                        anchors.left: rowIcon.right
                        anchors.leftMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, parent.width * 0.3)
                        text: ProjectLogic.base(row.modelData.path)
                        font.pixelSize: Math.round(15 * Appearance.textScale)
                        strong: true
                    }
                    Label {
                        anchors.left: rowName.right
                        anchors.leftMargin: 10
                        anchors.right: rowRight.left
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: ProjectLogic.shown(row.modelData.path.replace(/\/[^\/]*$/, ""), root.home)
                        color: Theme.muted
                        elide: Text.ElideMiddle
                    }
                    Row {
                        id: rowRight
                        anchors.right: parent.right
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 10
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: (row.modelData.branch || "") + (row.modelData.changed ? "  ·  " + ProjectLogic.ago(row.modelData.changed, root.now).replace(/^changed /, "") : "")
                            color: Theme.subtext
                            small: true
                        }
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: !!row.modelData.project
                            width: visible ? projWord.implicitWidth + 16 : 0
                            height: 26
                            radius: Theme.radiusSmall
                            color: Theme.accent
                            Label {
                                id: projWord
                                anchors.centerIn: parent
                                text: "Project " + (row.modelData.project || "")
                                small: true
                                strong: true
                                color: Theme.accentInk
                            }
                        }
                    }
                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.pickRow(row.modelData)
                        onDoubleClicked: { root.pickRow(row.modelData); root.go(); }
                    }
                }
            }
        }

        // ---- The name, made from the folder.
        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            Label { text: "Name"; color: Theme.subtext; Layout.preferredWidth: implicitWidth }
            Field {
                id: nameField
                Layout.fillWidth: true
                placeholder: "my-app"
                onAccepted: root.go()
            }
        }
        Label {
            Layout.fillWidth: true
            visible: text !== ""
            text: root.error !== "" ? root.error : (nameField.text !== "" || root.named) ? root.problem : ""
            color: Theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }

        // The keys, as caps.
        Flow {
            Layout.fillWidth: true
            Layout.topMargin: 4
            visible: Ui.keysShown
            spacing: 16
            Repeater {
                model: ProjectLogic.hints(root.q, root.list.length, root.tgt && root.tgt.project ? "open" : root.canGo ? "add" : "")
                Row {
                    required property var modelData
                    spacing: 6
                    KeyChord { anchors.verticalCenter: parent.verticalCenter; keys: modelData[0]; quiet: true }
                    Label { anchors.verticalCenter: parent.verticalCenter; text: modelData[1]; small: true; color: Theme.muted }
                }
            }
        }
    }
}
