import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell.Services.Mpris
import qs.services
import qs.components
import "../../services/MediaLogic.js" as MediaLogic

// Media (ADR 0190), quiet and whole (ADR 0209), and since ADR 0226 it
// names the track and its app: the cover at the left with the app's icon
// on its corner; the title itself is the large line, "artist · app" under
// it, the three buttons beneath. Then where it is (elapsed, and the time
// left), and this player's own volume, shuffle and repeat where it has
// them. Space plays or pauses, ← and → go back and on, Shift+← and Shift+→
// seek ten seconds, 0 to 9 jump to 0% to 90%, ↑ and ↓ change the volume,
// S shuffles and R repeats. More than one player: each is a chip above.
// The bar's media cell, SUPER+CTRL+U or the menu.
FocusScope {
    id: root
    property Item first: playButton
    implicitHeight: col.implicitHeight
    readonly property var p: Media.player
    readonly property bool hasLength: root.p !== null && root.p.lengthSupported && root.p.length > 0

    // The keys at the foot: only what this player can do now.
    readonly property var hints: MediaLogic.hints({
        player: root.p !== null,
        playing: Media.playing,
        prevNext: root.p !== null && (root.p.canGoPrevious || root.p.canGoNext),
        seek: Media.canSeek,
        volume: Media.canVolume,
        shuffle: Media.canShuffle,
        loop: Media.canLoop,
        back: Ui.parentPage !== ""
    })

    // MPRIS sends the position only when asked: once a second, only while
    // this page is open (it is loaded only then) and the player plays.
    Timer {
        interval: 1000
        repeat: true
        running: root.p !== null && root.p.isPlaying
        triggeredOnStart: true
        onTriggered: if (root.p)
            root.p.positionChanged()
    }

    function loopWord() {
        if (root.p === null || root.p.loopState === MprisLoopState.None)
            return "Repeat off";
        return root.p.loopState === MprisLoopState.Track ? "Repeat track" : "Repeat playlist";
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
        if (key >= Qt.Key_0 && key <= Qt.Key_9 && !shift) {
            if (!Media.jump(key - Qt.Key_0))
                return false;
            summary.say(Media.time(root.p.position));
            return true;
        }
        if (key === Qt.Key_Up || key === Qt.Key_Down) {
            if (!Media.stepVolume(key === Qt.Key_Up ? 1 : -1))
                return false;
            summary.say("Volume " + MediaLogic.percent(root.p.volume));
            return true;
        }
        if (key === Qt.Key_S) {
            if (!Media.toggleShuffle())
                return false;
            summary.say(root.p.shuffle ? "Shuffle on" : "Shuffle off");
            return true;
        }
        if (key === Qt.Key_R) {
            if (!Media.cycleLoop())
                return false;
            summary.say(root.loopWord());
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
        Ui.key(event);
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

        // More than one player: a chip each, its app's icon, its name and a
        // small dot while it plays. Left and Right (or a click) choose.
        FocusScope {
            id: players
            Layout.fillWidth: true
            visible: MediaLogic.showChips(Media.players.length)
            implicitHeight: chipFlow.implicitHeight
            activeFocusOnTab: true
            Accessible.role: Accessible.Grouping
            Accessible.name: "Player, " + Media.appName
            Accessible.focusable: true
            readonly property int at: Media.players.indexOf(root.p)
            function choose(i) {
                const list = Media.players;
                if (i < 0 || i >= list.length)
                    return;
                Media.chosen = list[i].identity;
                summary.say(list[i].identity);
            }
            Keys.onPressed: event => {
                Ui.key(event, true);
                const k = event.key;
                if (k === Qt.Key_Left || k === Qt.Key_H)
                    players.choose(players.at - 1);
                else if (k === Qt.Key_Right || k === Qt.Key_L)
                    players.choose(players.at + 1);
                else
                    return;
                event.accepted = true;
            }
            Feel {
                selected: players.activeFocus
                anchors.topMargin: -4
                anchors.bottomMargin: -4
            }
            Flow {
                id: chipFlow
                width: parent.width
                spacing: 6
                Repeater {
                    model: Media.players
                    Rectangle {
                        id: chip
                        required property var modelData
                        required property int index
                        readonly property bool on: chip.modelData === root.p
                        width: chipRow.implicitWidth + 20
                        height: 28
                        radius: Theme.radiusSmall
                        // Fills only, as the do not disturb chips (ADR 0225).
                        color: on ? Theme.accent : (chipHover.hovered && !Ui.keysShown) ? Theme.surface : Theme.raised
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: chip.modelData.identity + (chip.modelData.isPlaying ? ", playing" : "")
                        Accessible.checked: on
                        HoverHandler {
                            id: chipHover
                        }
                        Row {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: 6
                            AppMark {
                                anchors.verticalCenter: parent.verticalCenter
                                row: ({
                                        app: chip.modelData.identity,
                                        icon: chip.modelData.desktopEntry || "",
                                        image: ""
                                    })
                                usePicture: false
                                lineIcon: "music"
                                size: 16
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.min(implicitWidth, 140)
                                text: chip.modelData.identity
                                small: true
                                strong: chip.on
                                color: chip.on ? Theme.accentInk : Theme.text
                            }
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: chip.modelData.isPlaying
                                width: 6
                                height: 6
                                radius: Theme.radiusSmall
                                color: chip.on ? Theme.accentInk : Theme.accent
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: players.choose(chip.index)
                        }
                    }
                }
            }
        }

        // The cover at the left; the track, its artist and app, and the
        // three buttons at its right.
        RowLayout {
            Layout.fillWidth: true
            spacing: 16

            Item {
                id: cover
                visible: root.p !== null
                Layout.preferredWidth: 164
                Layout.preferredHeight: 164
                Layout.alignment: Qt.AlignTop
                Rectangle {
                    anchors.fill: parent
                    color: Theme.raised
                    clip: true
                    Image {
                        id: art
                        anchors.fill: parent
                        source: root.p ? (root.p.trackArtUrl || "") : ""
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        sourceSize.width: 328
                        sourceSize.height: 328
                    }
                    Icon {
                        anchors.centerIn: parent
                        visible: art.status !== Image.Ready
                        name: "music"
                        size: 40
                        weight: 2
                        color: Theme.muted
                    }
                }
                // The app playing, as a small badge on the cover's corner.
                Rectangle {
                    id: badge
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    anchors.margins: 6
                    width: 30
                    height: 30
                    radius: Theme.radiusSmall
                    color: Theme.raised
                    border.color: Theme.border
                    border.width: Theme.borderWidth
                    AppMark {
                        anchors.centerIn: parent
                        row: root.p ? {
                            app: root.p.identity,
                            icon: root.p.desktopEntry || "",
                            image: ""
                        } : null
                        usePicture: false
                        lineIcon: "music"
                        size: 20
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.preferredHeight: root.p !== null ? cover.Layout.preferredHeight : -1
                Layout.alignment: Qt.AlignTop
                spacing: 0

                // The answer first: the track itself.
                Item {
                    id: summary
                    Layout.fillWidth: true
                    implicitHeight: sumName.implicitHeight + sumLine.implicitHeight + 4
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
                        text: MediaLogic.headline(root.p !== null, Media.title, Media.appName)
                        font.pixelSize: Math.round(24 * Appearance.textScale)
                        font.weight: Font.DemiBold
                        lineHeight: 0.95
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    Label {
                        id: sumLine
                        anchors.top: sumName.bottom
                        anchors.topMargin: 4
                        anchors.left: parent.left
                        anchors.right: parent.right
                        text: summary.said !== "" ? "✓ " + summary.said : root.p === null ? "Play music or a video in any app and it shows here." : MediaLogic.subline(Media.artist, Media.appName)
                        wrapMode: root.p === null ? Text.Wrap : Text.NoWrap
                        elide: root.p === null ? Text.ElideNone : Text.ElideRight
                        color: summary.said !== "" ? Theme.success : Theme.muted
                    }
                }

                Item {
                    Layout.fillHeight: true
                }

                Row {
                    visible: root.p !== null
                    Layout.leftMargin: -8
                    spacing: 4
                    IconButton {
                        name: "skip-back"
                        label: "Previous"
                        size: 22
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
                        width: 52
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
                            size: 24
                            weight: 2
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
                        size: 22
                        implicitWidth: 44
                        implicitHeight: 44
                        enabled: root.p !== null && root.p.canGoNext
                        onClicked: {
                            Media.next();
                            summary.say("Next");
                        }
                    }
                }
            }
        }

        // Where it is: the line fills; press or drag on it to seek where the
        // player can. Elapsed at the left, the time left at the right.
        ColumnLayout {
            Layout.fillWidth: true
            visible: root.hasLength
            spacing: 2
            Item {
                id: line
                Layout.fillWidth: true
                implicitHeight: 16
                property bool dragging: false
                property real dragAt: 0
                readonly property real shown: dragging ? dragAt : root.hasLength ? Math.min(1, root.p.position / root.p.length) : 0
                readonly property real shownSeconds: root.hasLength ? (dragging ? dragAt * root.p.length : root.p.position) : 0
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: 4
                    radius: Theme.radiusSmall
                    color: Theme.raised
                }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * line.shown
                    height: 4
                    radius: Theme.radiusSmall
                    color: Theme.accent
                    Behavior on width {
                        enabled: !Theme.reducedMotion && !line.dragging
                        NumberAnimation {
                            duration: Theme.motion / 2
                        }
                    }
                }
                Rectangle {
                    visible: Media.canSeek && ((seekArea.containsMouse && !Ui.keysShown) || line.dragging)
                    anchors.verticalCenter: parent.verticalCenter
                    x: parent.width * line.shown - width / 2
                    width: 12
                    height: 12
                    radius: Theme.radiusSmall
                    color: Theme.surface
                    border.color: Theme.accent
                    border.width: 2
                }
                MouseArea {
                    id: seekArea
                    anchors.fill: parent
                    anchors.topMargin: -4
                    anchors.bottomMargin: -4
                    enabled: Media.canSeek
                    hoverEnabled: true
                    preventStealing: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onPressed: m => {
                        line.dragAt = MediaLogic.fraction(m.x, width);
                        line.dragging = true;
                    }
                    onPositionChanged: m => {
                        if (line.dragging)
                            line.dragAt = MediaLogic.fraction(m.x, width);
                    }
                    onReleased: {
                        if (line.dragging && root.hasLength)
                            Media.seekTo(line.dragAt * root.p.length);
                        line.dragging = false;
                    }
                    onCanceled: line.dragging = false
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Label {
                    text: Media.time(line.shownSeconds)
                    small: true
                    color: Theme.muted
                    font.features: {
                        "tnum": 1
                    }
                }
                Item {
                    Layout.fillWidth: true
                }
                Label {
                    text: root.hasLength ? MediaLogic.timeLeft(line.shownSeconds, root.p.length) : ""
                    small: true
                    color: Theme.muted
                    font.features: {
                        "tnum": 1
                    }
                }
            }
        }

        // This player's own volume, shuffle and repeat, where it has them.
        RowLayout {
            Layout.fillWidth: true
            visible: Media.canVolume || Media.canShuffle || Media.canLoop
            spacing: 10

            Icon {
                visible: Media.canVolume
                name: Media.volume > 0 ? "volume" : "volume-x"
                size: 18
                weight: 2
                color: Theme.subtext
            }
            Item {
                id: vol
                visible: Media.canVolume
                Layout.fillWidth: true
                implicitHeight: 28
                Accessible.role: Accessible.Slider
                Accessible.name: "Volume of " + Media.appName
                Accessible.description: MediaLogic.percent(Media.volume)
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: 4
                    radius: Theme.radiusSmall
                    color: Theme.raised
                }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * Math.max(0, Math.min(1, Media.volume))
                    height: 4
                    radius: Theme.radiusSmall
                    color: Theme.accent
                }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    x: parent.width * Math.max(0, Math.min(1, Media.volume)) - width / 2
                    width: 12
                    height: 12
                    radius: Theme.radiusSmall
                    color: Theme.surface
                    border.color: Theme.accent
                    border.width: 2
                }
                MouseArea {
                    anchors.fill: parent
                    preventStealing: true
                    cursorShape: Qt.PointingHandCursor
                    onPressed: m => Media.setVolume(MediaLogic.fraction(m.x, width))
                    onPositionChanged: m => {
                        if (pressed)
                            Media.setVolume(MediaLogic.fraction(m.x, width));
                    }
                }
            }
            Label {
                visible: Media.canVolume
                Layout.preferredWidth: 38
                horizontalAlignment: Text.AlignRight
                text: MediaLogic.percent(Media.volume)
                small: true
                color: Theme.subtext
                font.features: {
                    "tnum": 1
                }
            }
            Item {
                visible: !Media.canVolume
                Layout.fillWidth: true
            }
            OptionChip {
                visible: Media.canShuffle
                icon: "shuffle"
                label: "Shuffle"
                on: root.p !== null && root.p.shuffle === true
                onClicked: root.act(Qt.Key_S, false)
            }
            OptionChip {
                visible: Media.canLoop
                icon: root.p !== null && root.p.loopState === MprisLoopState.Track ? "repeat-1" : "repeat"
                label: root.loopWord()
                on: root.p !== null && root.p.loopState !== MprisLoopState.None
                onClicked: root.act(Qt.Key_R, false)
            }
        }

        KeyHints {
            Layout.fillWidth: true
            hints: root.hints
        }
    }

    // Shuffle and repeat: an icon chip, filled with the accent while on.
    component OptionChip: Rectangle {
        id: oc
        property string icon: ""
        property string label: ""
        property bool on: false
        signal clicked
        implicitWidth: 36
        implicitHeight: 28
        radius: Theme.radiusSmall
        color: on ? Theme.accent : (ocHover.hovered && !Ui.keysShown) ? Theme.surface : Theme.raised
        Accessible.role: Accessible.CheckBox
        Accessible.name: label
        Accessible.checked: on
        Accessible.onPressAction: oc.clicked()
        HoverHandler {
            id: ocHover
        }
        Icon {
            anchors.centerIn: parent
            name: oc.icon
            size: 18
            weight: 2
            color: oc.on ? Theme.accentInk : Theme.subtext
        }
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: oc.clicked()
        }
    }
}
