import QtQuick
import qs.services
import "../services/Sound.js" as Sound

// One sound in the Sound panel (ADR 0198): its icon, its name and level on
// one line, a clear 6 px bar under them with a square knob where the level
// stands that fills with the level. Nothing else.
// Left and Right (H and L) move by 5, Shift by 1, 1 to 9 jump to 10 to 90
// percent and 0 to 100, M mutes. With `max` 150 a small mark shows where
// 100 is, and the part past it is drawn in the warning colour.
// ADR 0213: an app's row shows the app's own icon (`app`), and a row with a
// `peak` (0..1, PipeWire's live level) shows it as twelve small cells, so
// a person sees the sound, or their voice, before they hear it.
FocusScope {
    id: root
    property string icon: "volume"
    property string title: ""
    property string detail: ""      // a quiet word after the name: the device
    property real value: 0          // 0..max
    property int max: 100
    property bool muted: false
    property var app: null          // { app, icon } for AppMark, or null
    property real peak: -1          // live level 0..1; below 0 hides it
    property real pulse: 0          // ADR 0293: an app's live sound, 0..1, as a glow
    property var wave: null         // ADR 0293: levels 0..1, oldest first, drawn under the slider; null hides it
    property bool waveOff: false    // the wave lies flat (the microphone is muted)
    property color detailColor: Theme.muted
    readonly property bool waveOpen: wave !== null
    readonly property bool selected: activeFocus
    signal moved(real value)
    signal muteToggled

    // ADR 0350: the knob fits inside the row's light. `reach` is the
    // radius of the most the knob ever draws (chosen, with its halo); the
    // track is inset at both ends so that, at either end, it keeps the
    // same gap (Theme.sliderInset) to the light's side as to its foot.
    readonly property real reach: Theme.sliderKnobLit / 2 + Theme.sliderHalo
    readonly property real pad: reach + Theme.sliderInset - Theme.rowBleed
    // How far the mute icon's click target reaches past the icon. The
    // slider's own target starts where it ends, so the two never overlap
    // and a click on the icon always mutes (ADR 0350).
    readonly property real muteReach: 6
    // ADR 0293: the microphone test opens down under the row's own slider.
    implicitHeight: track.anchors.topMargin + track.height / 2 + reach + Theme.sliderInset - Theme.rowBleedY + (waveOpen ? 38 : 0)
    Behavior on implicitHeight { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
    activeFocusOnTab: true
    Accessible.role: Accessible.Slider
    Accessible.name: title
    Accessible.description: Math.round(value) + "%" + (muted ? ", muted" : "")
    Accessible.focusable: true
    Accessible.onIncreaseAction: set(value + 5)
    Accessible.onDecreaseAction: set(value - 5)

    // ADR 0302: on a line that goes past 100, the hand is held at 100 for
    // a little (3 points either side), so full is easy to find and going
    // past it is a choice. Only the hand: the keys step as they did.
    function magnet(v) {
        return root.max > 100 && Math.abs(v - 100) < 3 ? 100 : v;
    }
    function set(v) {
        const c = Math.max(0, Math.min(root.max, Math.round(v)));
        if (c !== Math.round(root.value)) root.moved(c);
    }

    Keys.onPressed: event => {
        Ui.key(event, true);
        const k = event.key;
        const step = (event.modifiers & Qt.ShiftModifier) ? 1 : 5;
        if (k === Qt.Key_Right || k === Qt.Key_L) { set(value + step); event.accepted = true; }
        else if (k === Qt.Key_Left || k === Qt.Key_H) { set(value - step); event.accepted = true; }
        else if (k >= Qt.Key_1 && k <= Qt.Key_9) { set((k - Qt.Key_0) * 10); event.accepted = true; }
        else if (k === Qt.Key_0) { set(100); event.accepted = true; }
        else if (k === Qt.Key_M) { root.muteToggled(); event.accepted = true; }
    }

    // ADR 0200: the same answer as every panel row when chosen.
    Feel { selected: root.selected; anchors.topMargin: -Theme.rowBleedY; anchors.bottomMargin: -Theme.rowBleedY }

    readonly property color ink: root.muted ? Theme.muted : (root.selected ? Theme.accent : Theme.text)

    AppMark {
        visible: root.app !== null && !root.muted
        anchors.fill: ic
        row: root.app ? { app: root.app.app, icon: root.app.icon, image: "" } : null
        size: 16
    }
    Icon {
        id: ic
        objectName: "muteIcon"
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.topMargin: 6
        opacity: root.app !== null && !root.muted ? 0 : 1
        name: root.muted ? "volume-x" : root.icon
        size: 16
        color: root.muted ? Theme.muted : (root.selected ? Theme.accent : Theme.subtext)
        MouseArea { objectName: "muteMouse"; anchors.fill: parent; anchors.margins: -root.muteReach; onClicked: { root.forceActiveFocus(); root.muteToggled(); } }
    }
    Label {
        id: name
        anchors.left: ic.right
        anchors.leftMargin: 10
        anchors.verticalCenter: ic.verticalCenter
        width: Math.min(implicitWidth, root.width - ic.width - pct.width - 40)
        elide: Text.ElideRight
        text: root.title
        color: root.selected ? Theme.text : Theme.subtext
    }
    Label {
        anchors.left: name.right
        anchors.leftMargin: 8
        anchors.right: meter.visible ? meter.left : pct.left
        anchors.rightMargin: 8
        anchors.verticalCenter: ic.verticalCenter
        elide: Text.ElideRight
        text: root.detail
        small: true
        color: root.detailColor
    }
    // The live level: twelve cells, lit from the left.
    Row {
        id: meter
        visible: root.peak >= 0 && !root.muted
        anchors.right: pct.left
        anchors.rightMargin: 10
        anchors.verticalCenter: ic.verticalCenter
        spacing: 2
        readonly property int lit: Sound.peakCells(root.peak, 12)
        Repeater {
            model: 12
            Rectangle {
                required property int index
                width: 4
                height: 8
                color: index < meter.lit ? (index >= 11 ? Theme.warning : root.selected ? Theme.accent : Theme.text) : Theme.border
            }
        }
    }
    Label {
        id: pct
        anchors.right: parent.right
        anchors.verticalCenter: ic.verticalCenter
        text: root.muted ? "Muted" : Math.round(root.value) + "%"
        small: true
        font.features: { "tnum": 1 }
        color: root.muted ? Theme.muted : (root.value > 100 ? Theme.warning : root.selected ? Theme.accent : Theme.subtext)
    }

    Item {
        id: track
        anchors.left: parent.left
        anchors.leftMargin: root.pad
        anchors.right: parent.right
        anchors.rightMargin: root.pad
        anchors.top: parent.top
        anchors.topMargin: 36
        height: 6
        readonly property real full: width / root.max
        // ADR 0246: a rounded track and a round knob that follow the hand
        // in the same frame (no easing behind the pointer).
        // ADR 0302: the groove is the shell's glass, its edge included.
        Rectangle { anchors.fill: parent; radius: height / 2; color: Theme.glassHover; border.width: 1; border.color: Theme.glassEdge }
        // ADR 0293: the app's own sound, live: a soft glow that swells
        // round its level as it plays and settles when it is quiet.
        Rectangle {
            id: glow
            visible: root.pulse > 0.01 && !root.muted
            anchors.verticalCenter: parent.verticalCenter
            x: -3
            width: Math.max(height, track.full * Math.min(root.value, root.max) + 6)
            height: 6 + 8 * root.pulse
            radius: height / 2
            color: Qt.alpha(Theme.accent, 0.06 + 0.22 * root.pulse)
        }
        // ADR 0287: the level in the accent, a gentle gradient as the
        // panels' pills (ADR 0286); muted, quiet.
        Rectangle {
            width: track.full * Math.min(root.muted ? 0 : root.value, 100)
            height: parent.height
            radius: height / 2
            color: root.muted ? Theme.muted : Theme.accent
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: root.muted ? Theme.muted : Theme.accent }
                GradientStop { position: 1; color: root.muted ? Theme.muted : Qt.lighter(Theme.accent, 1.22) }
            }
        }
        Rectangle {
            visible: !root.muted && root.value > 100
            x: track.full * 100
            width: track.full * (root.value - 100)
            height: parent.height
            radius: height / 2
            color: Theme.warning
        }
        // Where 100 percent is, on a line that goes past it.
        Rectangle {
            visible: root.max > 100
            x: track.full * 100 - 1
            y: -3
            width: 2
            height: 12
            color: Theme.muted
        }
        // The knob: where the level stands, round (ADR 0246).
        // A soft halo under the knob while it is chosen or held.
        Rectangle {
            objectName: "sliderHalo"
            visible: !root.muted && (root.selected || knobMouse.pressed || root.pulse > 0.01)
            anchors.centerIn: knob
            // ADR 0293: it breathes with the app's sound.
            // ADR 0350: never wider than the reach the row leaves room for.
            width: Math.min(2 * root.reach, knob.width + (root.selected || knobMouse.pressed ? 2 : 1) * Theme.sliderHalo + Theme.sliderHalo * root.pulse)
            height: width
            radius: width / 2
            color: Qt.alpha(Theme.accent, (root.selected || knobMouse.pressed ? 0.18 : 0.05) + 0.12 * root.pulse)
        }
        Rectangle {
            id: knob
            objectName: "sliderKnob"
            readonly property real at: track.full * (root.muted ? 0 : Math.min(root.value, root.max))
            // Its centre runs the whole track; the track's inset keeps it
            // (and its halo) inside the row's light at both ends.
            x: at - width / 2
            anchors.verticalCenter: parent.verticalCenter
            width: root.selected ? Theme.sliderKnobLit : Theme.sliderKnob
            height: width
            radius: width / 2
            color: root.muted ? Theme.muted : (root.value > 100 ? Theme.warning : Qt.lighter(Theme.accent, 1.22))
            border.color: Theme.surface
            border.width: 3
        }
        MouseArea {
            id: knobMouse
            objectName: "sliderMouse"
            anchors.fill: parent
            anchors.leftMargin: -root.pad
            anchors.rightMargin: -root.pad
            // Up to the foot of the mute icon's target, never into it.
            anchors.topMargin: ic.y + ic.height + root.muteReach - track.y
            anchors.bottomMargin: -8
            onPressed: mouse => { root.forceActiveFocus(); root.set(root.magnet((mouse.x - root.pad) / track.full)); }
            onPositionChanged: mouse => { if (pressed) root.set(root.magnet((mouse.x - root.pad) / track.full)); }
        }
        // ADR 0302: the level while the hand holds it.
        SliderBubble {
            y: -height - 10
            z: 2
            shown: knobMouse.pressed && !root.muted
            text: Math.round(root.value) + "%"
            at: knob.x + knob.width / 2
            span: track.width
        }
    }

    // ADR 0293: the microphone test's wave: the last two seconds of the
    // voice as soft bars mirrored about the middle, older bars fading back,
    // drawn under the slider; flat while the microphone is muted.
    Canvas {
        id: waveCanvas
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: track.bottom
        anchors.topMargin: 12
        height: 32
        visible: root.waveOpen
        opacity: root.waveOpen ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }
        Accessible.role: Accessible.Indicator
        Accessible.name: "Microphone test"
        Accessible.description: root.detail
        property var levels: root.wave || []
        property bool off: root.waveOff
        onLevelsChanged: requestPaint()
        onOffChanged: requestPaint()
        onWidthChanged: requestPaint()
        onPaint: {
            const c = getContext("2d");
            c.reset();
            const n = 40, gap = 3, bw = Math.max(1, (width - gap * (n - 1)) / n), mid = height / 2;
            const lv = levels.length === n ? levels : Sound.pushWave(levels, 0, n);
            const g = c.createLinearGradient(0, 0, width, 0);
            g.addColorStop(0, Qt.alpha(off ? Theme.muted : Theme.accent, 0.18));
            g.addColorStop(0.75, Qt.alpha(off ? Theme.muted : Theme.accent, 0.75));
            g.addColorStop(1, off ? Theme.muted : Qt.lighter(Theme.accent, 1.22));
            c.fillStyle = g;
            for (let i = 0; i < n; i++) {
                const h = Math.max(bw, (off ? 0 : lv[i]) * (height - 2));
                const x = i * (bw + gap), y = mid - h / 2, r = Math.min(bw / 2, h / 2);
                c.beginPath();
                c.moveTo(x + r, y);
                c.arcTo(x + bw, y, x + bw, y + h, r);
                c.arcTo(x + bw, y + h, x, y + h, r);
                c.arcTo(x, y + h, x, y, r);
                c.arcTo(x, y, x + bw, y, r);
                c.closePath();
                c.fill();
            }
        }
    }
}
