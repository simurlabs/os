import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import qs.services
import qs.components
import "../../services/About.js" as AboutText

// The About room (ADR 0257, after 0218). Simurvan's own logo first, sharp
// at any scale (SimurghLogo), with the system's name, its version and
// channel and the build as the headline; then memory, disk and how long
// it has been running at a glance; then this computer and its software in
// two plain groups. Every value is what `simurvan system about` read from
// the machine when the room opened (System.loadAbout, one call, no
// polling); a value it did not give has no row. "Copy system info" (C)
// puts it all on the clipboard as plain text for a bug report; D runs the
// health check.
//
// The card is a square (Saman, 2026-12-21): as wide as it is tall, 720 px
// or as much as the screen leaves above the bar (the card's 48 px of air
// and its 18 px padding on each side), never under 560. The groups stand
// side by side so everything fits in the square from 1366x768 up, and the
// content fills it evenly: the room left over goes to the rows and the
// gaps, the foot on the card's bottom edge (Saman, 2026-12-21 20:28). On a
// shorter screen, or for a machine with more than the square holds, the
// groups scroll under the headline; the card is never stretched. Every
// screen, graphics card, battery and drive the machine has gets a row; a
// second of a kind continues the row above.
FocusScope {
    id: root
    property Item first: copyButton
    // ADR 0301: the headline, then the body's parts, arrive in turn.
    readonly property var arrivalSections: [head].concat(Array.prototype.slice.call(body.children))
    // The height of the screen the card is on (its panel window's).
    property real screenHeight: root.Window.window ? root.Window.window.height : (Screen.height > 0 ? Screen.height : 1080)
    readonly property int side: Math.round(Math.max(560, Math.min(720, root.screenHeight - (Layers.bar.height || 32) - 48)))
    readonly property int preferredWidth: root.side
    // A sheet keeps its own size (ADR 0274).
    readonly property bool sheet: true
    readonly property var a: System.about
    readonly property var glance: AboutText.glance(root.a)
    readonly property var groups: AboutText.groups(root.a)
    readonly property string channel: AboutText.channel(root.a.channel)
    // What the screen leaves the card above the bar (Panel.qml caps the
    // card there too).
    readonly property real room: root.screenHeight - (Layers.bar.height || 32) - 48
    // The card adds 18 px of padding on each side: the page is as tall as
    // the card is wide, less that, so the card is square; on a screen too
    // short for that, as tall as the screen leaves, and the groups scroll.
    implicitHeight: Math.min(root.side, root.room) - 36

    LayoutMirroring.enabled: Ui.rightToLeft
    LayoutMirroring.childrenInherit: true

    Component.onCompleted: System.loadAbout()

    function copy() {
        Quickshell.execDetached(["wl-copy", "--", AboutText.text(root.a)]);
        copyButton.said = true;
        saidTimer.restart();
    }
    function health() {
        Ui.close();
        System.run("doctor");
    }
    // The widest name of a group, in whole pixels of the rows' type.
    function nameWidth(g) {
        return Math.ceil(g.rows.reduce((w, r) => Math.max(w, keyMetrics.advanceWidth(r[0])), 0));
    }
    // The row shared between the groups by what each holds on one line:
    // all of it when it fits, with the rest shared out evenly; else in
    // proportion, each between two and three fifths of it. Whole pixels.
    function share(naturals, avail) {
        const n = naturals.length;
        if (n === 0 || !(avail > 0))
            return [];
        if (n === 1)
            return [Math.floor(avail)];
        const sum = naturals.reduce((a, b) => a + b, 0);
        let ws;
        if (sum <= avail) {
            const extra = (avail - sum) / n;
            ws = naturals.map(x => x + extra);
        } else {
            ws = naturals.map(x => Math.min(0.6, Math.max(0.4 / (n - 1), x / sum)) * avail);
            const s2 = ws.reduce((a, b) => a + b, 0);
            ws = ws.map(x => x * avail / s2);
        }
        ws = ws.map(Math.floor);
        ws[n - 1] += Math.floor(avail) - ws.reduce((a, b) => a + b, 0);
        return ws;
    }
    Timer {
        id: saidTimer
        interval: 1800
        onTriggered: copyButton.said = false
    }

    Keys.onPressed: event => {
        Ui.key(event);
        if (event.key === Qt.Key_C) {
            root.copy();
            event.accepted = true;
        } else if (event.key === Qt.Key_D) {
            root.health();
            event.accepted = true;
        }
    }

    // ---- The headline: the logo, the name, the version and channel, the
    // build; the copy button on the far edge.
    Item {
        id: head
        width: parent.width
        height: 40 + 116

        PageHeader {
            id: header
            width: parent.width
            title: "About"
            onBack: Ui.back()
        }

        SimurghLogo {
            id: logo
            anchors.left: parent.left
            anchors.top: header.bottom
            anchors.topMargin: 6
            size: 104
        }

        Column {
            anchors.left: logo.right
            anchors.leftMargin: 22
            anchors.right: copyButton.left
            anchors.rightMargin: 12
            anchors.verticalCenter: logo.verticalCenter
            spacing: 6

            Label {
                width: parent.width
                text: root.a.system || "Simurvan"
                font.pixelSize: Math.round(32 * Appearance.textScale)
                strong: true
                horizontalAlignment: Text.AlignLeft
            }
            Row {
                spacing: 10
                // Held by its height from the start, so nothing moves when
                // the version arrives.
                height: 24
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: text !== ""
                    text: root.a.version || ""
                    font.pixelSize: Math.round(16 * Appearance.textScale)
                    color: Theme.subtext
                }
                Rectangle {
                    id: channelChip
                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.channel !== ""
                    width: chipText.implicitWidth + 18
                    height: 22
                    radius: Math.min(height / 2, Theme.radiusPill)
                    color: Theme.accentSoft
                    Label {
                        id: chipText
                        anchors.centerIn: parent
                        text: root.channel
                        small: true
                        strong: true
                        color: Theme.accent
                    }
                }
            }
            Label {
                width: parent.width
                visible: text !== ""
                text: AboutText.buildLine(root.a)
                small: true
                font.features: {
                    "tnum": 1
                }
                color: Theme.muted
                horizontalAlignment: Text.AlignLeft
            }
        }

        Button {
            id: copyButton
            property bool said: false
            anchors.right: parent.right
            anchors.verticalCenter: logo.verticalCenter
            icon: said ? "check" : "clipboard"
            text: said ? "Copied" : "Copy system info"
            label: "Copy system info as plain text"
            primary: true
            onClicked: root.copy()
        }
    }

    // ---- The rest, scrolling under the headline when the screen is short.
    Flickable {
        id: flick
        objectName: "aboutScroll"
        anchors.top: head.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.implicitHeight - head.height
        contentWidth: width
        contentHeight: body.height
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        // A control that takes the keys is brought into view.
        function show(item) {
            const p = item.mapToItem(body, 0, 0);
            if (p.y < flick.contentY)
                flick.contentY = Math.max(0, p.y - 8);
            else if (p.y + item.height > flick.contentY + flick.height)
                flick.contentY = Math.min(flick.contentHeight - flick.height, p.y + item.height - flick.height + 8);
        }

        // The page fills the square: the body is at least as tall as what
        // it scrolls in, and the room left over goes to the rows (each a
        // little more air, up to a bound) and to the gaps between the
        // parts, with the foot on the card's bottom edge. When it is taller
        // it scrolls under the headline.
        ColumnLayout {
            id: body
            width: flick.width
            height: Math.max(implicitHeight, flick.height)
            spacing: 0

            // At a glance: memory, disk, running for.
            RowLayout {
                id: glanceRow
                Layout.fillWidth: true
                Layout.topMargin: 8
                visible: root.glance.length > 0
                spacing: 10
                Repeater {
                    model: root.glance
                    delegate: Rectangle {
                        id: tile
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        implicitHeight: 94
                        radius: Theme.radiusSmall
                        color: Theme.raised

                        Column {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 3
                            Label {
                                width: parent.width
                                text: tile.modelData[0]
                                small: true
                                color: Theme.muted
                                horizontalAlignment: Text.AlignLeft
                            }
                            Label {
                                width: parent.width
                                text: tile.modelData[1]
                                font.pixelSize: Math.round(20 * Appearance.textScale)
                                font.features: {
                                    "tnum": 1
                                }
                                strong: true
                                horizontalAlignment: Text.AlignLeft
                            }
                            Label {
                                width: parent.width
                                text: tile.modelData[2]
                                small: true
                                font.features: {
                                    "tnum": 1
                                }
                                color: Theme.subtext
                                horizontalAlignment: Text.AlignLeft
                            }
                        }
                        // How full: a hairline track and the part in use.
                        Rectangle {
                            visible: tile.modelData[3] >= 0
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.margins: 14
                            height: 3
                            radius: height / 2
                            color: Theme.border
                            Rectangle {
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: Math.max(3, Math.round(parent.width * Math.min(1, tile.modelData[3])))
                                radius: height / 2
                                color: tile.modelData[3] >= 0.9 ? Theme.warning : Theme.accent
                            }
                        }
                    }
                }
            }

            // The gap under the tiles grows with the room, a little.
            Item {
                Layout.fillHeight: true
                Layout.minimumHeight: 14
                Layout.preferredHeight: 14
                Layout.maximumHeight: 30
            }

            // A name column only as wide as its longest name, measured in
            // the rows' own type (names and values share it).
            Label {
                id: keyType
                visible: false
            }
            FontMetrics {
                id: keyMetrics
                font: keyType.font
            }

            // This computer, then its software, side by side. Each group's
            // width is worked out here from what it holds, before the
            // layout runs, so a value that wraps never changes the width it
            // wrapped in (no second pass of the layout).
            RowLayout {
                id: groupsRow
                objectName: "aboutGroups"
                // What each group holds on one line: its longest name, the
                // gap, its longest value.
                readonly property var naturals: root.groups.map(g => 2 + root.nameWidth(g) + 16 + Math.ceil(g.rows.reduce((w, r) => Math.max(w, keyMetrics.advanceWidth(r[1])), 0)) + 2)
                readonly property var widths: root.share(groupsRow.naturals, body.width - groupsRow.spacing * Math.max(0, root.groups.length - 1))
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 24
                visible: root.groups.length > 0
                Repeater {
                    model: root.groups
                    delegate: ColumnLayout {
                        id: group
                        required property var modelData
                        required property int index
                        // The longest name in this group, in whole pixels.
                        readonly property int keyWidth: root.nameWidth(group.modelData)
                        readonly property int colWidth: groupsRow.widths[group.index] || 0
                        Layout.preferredWidth: group.colWidth
                        Layout.minimumWidth: group.colWidth
                        Layout.maximumWidth: group.colWidth
                        Layout.fillHeight: true
                        Layout.alignment: Qt.AlignTop
                        spacing: 0
                        SectionTitle {
                            Layout.fillWidth: true
                            text: group.modelData.title
                        }
                        Repeater {
                            model: group.modelData.rows
                            delegate: Item {
                                id: row
                                objectName: "aboutRow"
                                required property var modelData
                                required property int index
                                readonly property bool more: !!row.modelData[3]
                                readonly property real natural: Math.max(28, lines.implicitHeight + (row.more ? 4 : 8))
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.minimumHeight: row.natural
                                Layout.preferredHeight: row.natural
                                // The air a row takes from the room left over.
                                Layout.maximumHeight: row.natural + (row.more ? 6 : 14)
                                Rectangle {
                                    visible: row.index > 0 && !row.more
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    height: 1
                                    color: Theme.border
                                    opacity: 0.6
                                }
                                Label {
                                    id: key
                                    objectName: "aboutKey"
                                    anchors.left: parent.left
                                    anchors.leftMargin: 2
                                    anchors.top: lines.top
                                    width: group.keyWidth
                                    height: value.lineHeightPx
                                    text: row.modelData[0]
                                    color: Theme.muted
                                    horizontalAlignment: Text.AlignLeft
                                }
                                Column {
                                    id: lines
                                    anchors.left: key.right
                                    anchors.leftMargin: 16
                                    anchors.verticalCenter: parent.verticalCenter
                                    // From the group's own width, never the
                                    // width the layout is still settling.
                                    width: Math.max(0, group.colWidth - 2 - group.keyWidth - 16 - 2)
                                    spacing: 1
                                    Label {
                                        id: value
                                        objectName: "aboutValue"
                                        readonly property real lineHeightPx: value.lineCount > 0 ? value.implicitHeight / value.lineCount : value.implicitHeight
                                        width: parent.width
                                        text: AboutText.keep(row.modelData[1])
                                        wrapMode: Text.WordWrap
                                        elide: Text.ElideNone
                                        horizontalAlignment: Text.AlignLeft
                                    }
                                    Label {
                                        width: parent.width
                                        visible: text !== ""
                                        text: AboutText.keep(row.modelData[2] || "")
                                        small: true
                                        color: Theme.muted
                                        wrapMode: Text.WordWrap
                                        elide: Text.ElideNone
                                        horizontalAlignment: Text.AlignLeft
                                    }
                                }
                            }
                        }
                        // The shorter group keeps its rows at the top.
                        Item {
                            Layout.fillHeight: true
                            Layout.preferredHeight: 0
                        }
                    }
                }
            }

            // What is left sits above the foot, so the foot meets the
            // card's bottom edge.
            Item {
                Layout.fillHeight: true
                Layout.minimumHeight: 16
                Layout.preferredHeight: 16
            }

            // The health check, the project's page, and whose it is.
            RowLayout {
                id: foot
                objectName: "aboutFoot"
                Layout.fillWidth: true
                spacing: 10
                Button {
                    id: healthButton
                    icon: "heart"
                    text: "Health check"
                    onClicked: root.health()
                    onActiveFocusChanged: if (activeFocus)
                        flick.show(this)
                }
                Button {
                    id: siteButton
                    visible: (root.a.home_url || "").indexOf("https://") === 0
                    icon: "code"
                    text: "Source code"
                    label: "Open the project's page"
                    onClicked: {
                        Ui.close();
                        Quickshell.execDetached(["xdg-open", root.a.home_url]);
                    }
                    onActiveFocusChanged: if (activeFocus)
                        flick.show(this)
                }
                Label {
                    Layout.fillWidth: true
                    Layout.leftMargin: 6
                    text: "Free software under the GPL-3.0. The Simurgh logo is Saman Shirdel's trademark."
                    small: true
                    color: Theme.muted
                    wrapMode: Text.WordWrap
                    elide: Text.ElideNone
                    horizontalAlignment: Text.AlignRight
                }
            }
        }
    }
}
