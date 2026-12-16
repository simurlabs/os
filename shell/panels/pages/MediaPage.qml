import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Media (ADR 0190), quiet and whole (ADR 0209). The answer first: playing,
// paused or nothing playing, and the app. Then a large square cover with
// the title and artist, where it is, and the three buttons. Space plays or
// pauses, ← and → go back and on, Shift+← and Shift+→ seek ten seconds.
// More than one player: each is a choice under the summary. The bar's
// media cell, SUPER+CTRL+U or the menu.
FocusScope {
    id: root
    property Item first: playButton
    implicitHeight: col.implicitHeight
    readonly property var p: Media.player

    // The keys at the foot: only what this player can do now.
    readonly property var hints: {
        const h = [];
        if (root.p === null)
            return [["Esc", Ui.parentPage !== "" ? "Back" : "Close"]];
        h.push(["Space", Media.playing ? "Pause" : "Play"]);
        if (root.p.canGoPrevious || root.p.canGoNext)
            h.push(["←→", "Back, on"]);
        if (Media.canSeek)
            h.push(["Shift+←→", "Seek"]);
        h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }

    // MPRIS sends the position only when asked: once a second while open.
    Timer {
        interval: 1000
        repeat: true
        running: root.p !== null && root.p.isPlaying
        triggeredOnStart: true
        onTriggered: if (root.p)
            root.p.positionChanged()
    }

    function act(key, shift) {
        if (key === Qt.Key_Space) {
            if (root.p === null || !root.p.canTogglePlaying)
                return false;
            const was = Media.playing;
            Media.toggle();
            summary.say(was ? "Paused" : "Playing");
            return true;
        }
        if (key !== Qt.Key_Left && key !== Qt.Key_Right)
            return false;
        const on = key === Qt.Key_Right;
        if (shift) {
            if (Media.seek(on ? 10 : -10))
                summary.say(on ? "10 s on" : "10 s back");
            return true;
        }
        if (root.p === null)
            return true;
        if (on && root.p.canGoNext) {
            Media.next();
            summary.say("Next");
        } else if (!on && root.p.canGoPrevious) {
            Media.previous();
            summary.say("Previous");
        }
        return true;
    }
    Keys.onPressed: event => {
        if (root.act(event.key, (event.modifiers & Qt.ShiftModifier) !== 0))
            event.accepted = true;
    }

    // The keyboard stays here when the player goes or a new one comes.
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root)
                Qt.callLater(() => {
                    if (playButton.visible && !playButton.activeFocus)
                        playButton.forceActiveFocus();
                    else if (!playButton.visible && !root.activeFocus)
                        root.forceActiveFocus();
                });
        }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 12

        PageHeader {
            Layout.fillWidth: true
            title: "Media"
            onBack: Ui.back()
        }

        // The answer first.
        Item {
            id: summary
            Layout.fillWidth: true
            implicitHeight: sumName.implicitHeight + sumLine.implicitHeight + 2
            property string said: ""
            function say(t) {
                said = t;
                sayTimer.restart();
            }
            Timer {
                id: sayTimer
                interval: 1800
                onTriggered: summary.said = ""
            }
            Label {
                id: sumName
                anchors.left: parent.left
                anchors.right: parent.right
                text: root.p === null ? "Nothing playing" : Media.playing ? "Playing" : "Paused"
                font.pixelSize: Math.round(24 * Appearance.textScale)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Label {
                id: sumLine
                anchors.top: sumName.bottom
                anchors.topMargin: 2
                anchors.left: parent.left
                anchors.right: parent.right
                text: summary.said !== "" ? "✓ " + summary.said : root.p === null ? "Play music or a video in any app and it shows here." : Media.appName
                small: true
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                color: summary.said !== "" ? Theme.success : Theme.muted
            }
        }

        Segmented {
            Layout.fillWidth: true
            visible: Media.players.length > 1
            label: "Player"
            options: Media.players.map(pl => ({
                        id: pl.identity,
                        label: pl.identity
                    }))
            current: root.p ? root.p.identity : ""
            onChosen: id => Media.chosen = id
        }

        RowLayout {
            Layout.fillWidth: true
            visible: root.p !== null
            spacing: 16
            // The cover, square; the music icon when there is none.
            Rectangle {
                Layout.preferredWidth: 120
                Layout.preferredHeight: 120
                color: Theme.raised
                clip: true
                Image {
                    id: art
                    anchors.fill: parent
                    source: root.p ? (root.p.trackArtUrl || "") : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    sourceSize.width: 240
                    sourceSize.height: 240
                }
                Icon {
                    anchors.centerIn: parent
                    visible: art.status !== Image.Ready
                    name: "music"
                    size: 36
                    color: Theme.muted
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 4
                Label {
                    Layout.fillWidth: true
                    text: Media.title
                    strong: true
                    font.pixelSize: Math.round(16 * Appearance.textScale)
                    color: Theme.text
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                Label {
                    Layout.fillWidth: true
                    visible: Media.artist !== ""
                    text: Media.artist
                    color: Theme.subtext
                }
            }
        }

        // Where it is: a thin line that fills; click to seek where it can.
        ColumnLayout {
            Layout.fillWidth: true
            visible: root.p !== null && root.p.lengthSupported && root.p.length > 0
            spacing: 4
            Item {
                Layout.fillWidth: true
                implicitHeight: 14
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: 2
                    color: Theme.raised
                }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: root.p && root.p.length > 0 ? parent.width * Math.min(1, root.p.position / root.p.length) : 0
                    height: 2
                    color: Theme.accent
                    Behavior on width {
                        enabled: !Theme.reducedMotion
                        NumberAnimation {
                            duration: Theme.motion / 2
                        }
                    }
                }
                MouseArea {
                    anchors.fill: parent
                    enabled: Media.canSeek
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: m => root.p.position = root.p.length * m.x / width
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Label {
                    text: root.p ? Media.time(root.p.position) : ""
                    small: true
                    color: Theme.muted
                    font.family: Theme.fontMono
                }
                Item {
                    Layout.fillWidth: true
                }
                Label {
                    text: root.p ? Media.time(root.p.length) : ""
                    small: true
                    color: Theme.muted
                    font.family: Theme.fontMono
                }
            }
        }

        Row {
            Layout.alignment: Qt.AlignHCenter
            visible: root.p !== null
            spacing: 12
            IconButton {
                name: "skip-back"
                label: "Previous"
                size: 18
                implicitWidth: 44
                implicitHeight: 44
                enabled: root.p !== null && root.p.canGoPrevious
                onClicked: {
                    Media.previous();
                    summary.say("Previous");
                }
            }
            Item {
                id: playButton
                width: 56
                height: 44
                activeFocusOnTab: true
                visible: root.p !== null
                Accessible.role: Accessible.Button
                Accessible.name: Media.playing ? "Pause" : "Play"
                Feel {
                    selected: playButton.activeFocus
                    anchors.leftMargin: 0
                    anchors.rightMargin: 0
                }
                Icon {
                    anchors.centerIn: parent
                    name: Media.playing ? "pause" : "play"
                    size: 22
                    color: Theme.accent
                }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.act(Qt.Key_Space, false)
                }
                Keys.onReturnPressed: root.act(Qt.Key_Space, false)
            }
            IconButton {
                name: "skip-forward"
                label: "Next"
                size: 18
                implicitWidth: 44
                implicitHeight: 44
                enabled: root.p !== null && root.p.canGoNext
                onClicked: {
                    Media.next();
                    summary.say("Next");
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            hints: root.hints
        }
    }
}
