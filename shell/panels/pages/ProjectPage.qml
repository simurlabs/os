import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.services
import qs.components

// New project (ADR 0187): pick a folder, name it, Add. The git folders in
// your home are offered first; any other folder can be typed. The project is
// written by `simurvan project add`, which checks the whole system.toml
// before it writes and keeps everything else in it; nobody opens the file.
// SUPER+CTRL+N, the rail's +, or the menu.
FocusScope {
    id: root
    property Item first: folderField.input
    implicitHeight: col.implicitHeight
    readonly property string home: Quickshell.env("HOME") || ""
    property var found: []
    property string error: ""
    property bool busy: false
    property bool named: false      // the name was typed, not made from the folder

    // A folder's name as a project name: a-z, 0-9 and "-", at most 32.
    function slug(path) {
        const base = path.replace(/\/+$/, "").split("/").pop() || "";
        return base.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 32);
    }
    function full(path) {
        const p = path.trim();
        return p === "~" ? root.home : (p.startsWith("~/") ? root.home + p.slice(1) : p);
    }
    function pick(path) {
        folderField.text = path.startsWith(root.home + "/") ? "~" + path.slice(root.home.length) : path;
        if (!root.named) nameField.text = root.slug(path);
        nameField.input.forceActiveFocus();
    }
    function add() {
        const path = root.full(folderField.text), name = nameField.text.trim();
        if (path === "" ) { folderField.input.forceActiveFocus(); return; }
        if (name === "") { nameField.input.forceActiveFocus(); return; }
        root.error = "";
        root.busy = true;
        adder.command = ["simurvan", "project", "add", "--name=" + name, "--", path];
        adder.running = true;
    }

    Process {
        id: adder
        stderr: StdioCollector { id: adderErr }
        onExited: code => {
            root.busy = false;
            if (code === 0) {
                const name = nameField.text.trim();
                folderField.text = ""; nameField.text = ""; root.named = false;
                Ui.close();
                Projects.pending = name;      // opened once the list has it
            } else {
                root.error = adderErr.text.replace(/^error: /, "").trim() || "Could not add the project";
            }
        }
    }
    // Git folders up to three deep in home, hidden folders skipped.
    Process {
        running: root.home !== ""
        command: ["find", root.home, "-mindepth", "1", "-maxdepth", "3",
            "(", "-name", ".git", "-printf", "%h\n", "-prune", ")", "-o",
            "(", "-name", ".*", "-prune", ")"]
        stdout: StdioCollector {
            onStreamFinished: {
                const taken = Projects.list.map(p => p.path);
                root.found = text.split("\n").filter(l => l !== "" && taken.indexOf(l) < 0).sort().slice(0, 40);
            }
        }
    }

    Connections {
        target: nameField.input
        function onTextEdited() { root.named = nameField.text !== ""; }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; title: "New project"; onBack: Ui.back() }

        SectionTitle { Layout.fillWidth: true; text: "Folder" }
        Field {
            id: folderField
            Layout.fillWidth: true
            placeholder: "~/code/my-app"
            onTextChanged: if (!root.named) nameField.text = root.slug(root.full(text))
            onAccepted: nameField.input.forceActiveFocus()
        }
        SectionTitle {
            Layout.fillWidth: true
            visible: root.found.length > 0
            text: "Git folders in your home"
            note: root.found.length + ""
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 200
            visible: root.found.length > 0
            Repeater {
                model: root.found
                ListRow {
                    required property string modelData
                    width: parent ? parent.width : 0
                    title: modelData.split("/").pop()
                    detail: modelData.startsWith(root.home + "/") ? "~" + modelData.slice(root.home.length) : modelData
                    leading: Component { Icon { name: "git-branch"; color: Theme.subtext } }
                    onActivated: root.pick(modelData)
                }
            }
        }

        SectionTitle { Layout.fillWidth: true; text: "Name"; note: "a-z, 0-9 and -" }
        Field {
            id: nameField
            Layout.fillWidth: true
            placeholder: "my-app"
            onAccepted: root.add()
        }
        Label {
            Layout.fillWidth: true
            visible: nameField.text !== ""
            text: "Opens on its own workspace, p:" + nameField.text.trim() + ", with a terminal in its folder."
            color: Theme.subtext
            small: true
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }
        Label {
            Layout.fillWidth: true
            visible: root.error !== ""
            text: root.error
            color: Theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }
        RowLayout {
            Layout.fillWidth: true
            Item { Layout.fillWidth: true }
            Button { text: "Cancel"; onClicked: Ui.back() }
            Button { text: root.busy ? "Adding…" : "Add project"; primary: true; onClicked: root.add() }
        }
        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["Tab", "Next"], ["Enter", "Add"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
