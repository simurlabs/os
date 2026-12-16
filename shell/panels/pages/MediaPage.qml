import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Media (ADR 0190): what is playing, its cover, where it is, and the three
// buttons. More than one player: each is a choice at the top. Space plays
// or pauses, ← and → go back and on. The bar's media cell, SUPER+CTRL+U
// or the menu.
FocusScope {
    id: root
    property Item first: playButton
    implicitHeight: col.implicitHeight
    readonly property var p: Media.player

    // MPRIS sends the position only when asked: once a second while open.
    Timer {
        interval: 1000
        repeat: true
        running: root.p !== null && root.p.isPlaying
        triggeredOnStart: true
        onTriggered: if (root.p) root.p.positionChanged()
    }
    Keys.onPressed: event => {
        if (event.key === Qt.Key_Space) { Media.toggle(); event.accepted = true; }
        else if (event.key === Qt.Key_Left) { Media.previous(); event.accepted = true; }
        else if (event.key === Qt.Key_Right) { Media.next(); event.accepted = true; }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 10

        PageHeader { Layout.fillWidth: true; title: "Media"; onBack: Ui.back() }

        Label {
            Layout.fillWidth: true
            visible: root.p === null
            text: "Nothing is playing. A browser tab, a music app or a video shows up here when it plays."
            color: Theme.subtext
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }

        Segmented {
            Layout.fillWidth: true
            visible: Media.players.length > 1
            label: "Player"
            options: Media.players.map(pl => ({ id: pl.identity, label: pl.identity }))
            current: root.p ? root.p.identity : ""
            onChosen: id => Media.chosen = id
        }

        RowLayout {
            Layout.fillWidth: true
            visible: root.p !== null
            spacing: 14
            // The cover, square; the music icon when there is none.
            Rectangle {
                Layout.preferredWidth: 96
                Layout.preferredHeight: 96
                color: Theme.raised
                border.color: Theme.border
                border.width: Theme.borderWidth
                clip: true
                Image {
                    id: art
                    anchors.fill: parent
                    source: root.p ? (root.p.trackArtUrl || "") : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    sourceSize.width: 192
                    sourceSize.height: 192
                }
                Icon { anchors.centerIn: parent; visible: art.status !== Image.Ready; name: "music"; size: 32; color: Theme.muted }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 3
                Label { Layout.fillWidth: true; text: Media.title; strong: true; font.pixelSize: 15; color: Theme.text }
                Label { Layout.fillWidth: true; visible: Media.artist !== ""; text: Media.artist; color: Theme.subtext }
                Label { Layout.fillWidth: true; visible: text !== ""; text: root.p ? (root.p.trackAlbum || "") : ""; small: true; color: Theme.muted }
                Label { Layout.fillWidth: true; text: root.p ? root.p.identity : ""; small: true; color: Theme.muted }
            }
        }

        // Where it is: a bar that fills, click to seek where it can.
        ColumnLayout {
            Layout.fillWidth: true
            visible: root.p !== null && root.p.lengthSupported && root.p.length > 0
            spacing: 4
            Item {
                Layout.fillWidth: true
                implicitHeight: 14
                Rectangle { anchors.verticalCenter: parent.verticalCenter; width: parent.width; height: 4; color: Theme.raised }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: root.p && root.p.length > 0 ? parent.width * Math.min(1, root.p.position / root.p.length) : 0
                    height: 4
                    color: Theme.accent
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: root.p !== null && root.p.canSeek
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: m => root.p.position = root.p.length * m.x / width
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Label { text: root.p ? Media.time(root.p.position) : ""; small: true; color: Theme.muted; font.family: Theme.fontMono }
                Item { Layout.fillWidth: true }
                Label { text: root.p ? Media.time(root.p.length) : ""; small: true; color: Theme.muted; font.family: Theme.fontMono }
            }
        }

        Row {
            Layout.alignment: Qt.AlignHCenter
            visible: root.p !== null
            spacing: 8
            IconButton { name: "skip-back"; label: "Previous"; size: 18; implicitWidth: 40; implicitHeight: 40; enabled: root.p !== null && root.p.canGoPrevious; onClicked: Media.previous() }
            Rectangle {
                id: playButton
                width: 48; height: 40
                color: Theme.accent
                activeFocusOnTab: true
                Accessible.role: Accessible.Button
                Accessible.name: Media.playing ? "Pause" : "Play"
                Icon { anchors.centerIn: parent; name: Media.playing ? "pause" : "play"; size: 18; color: Theme.accentInk }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Media.toggle() }
                Keys.onReturnPressed: Media.toggle()
                FocusRing {}
            }
            IconButton { name: "skip-forward"; label: "Next"; size: 18; implicitWidth: 40; implicitHeight: 40; enabled: root.p !== null && root.p.canGoNext; onClicked: Media.next() }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["Space", "Play or pause"], ["←→", "Back, on"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
