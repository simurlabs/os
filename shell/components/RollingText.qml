import QtQuick
import qs.services

// ADR 0300: a reading whose changed digits roll. When the text changes and
// keeps its length, each digit that changed rolls to its new value, up when
// the number grew and down when it fell, the way a car's odometer turns;
// everything else stays still. A change of length, or of anything that is
// not a digit, is simply shown. The digits are tabular so nothing shifts
// sideways, the motion is render-thread animators only, and with reduced
// motion the new value is simply there. A screen reader hears the value.
Item {
    id: root
    property string text: ""
    property alias font: probe.font
    property color color: Theme.text
    // +1 when the number grew, -1 when it fell, 0 for no number.
    property int direction: 0
    property string shown: text
    // One slot per character; the slots stay while the length does.
    property var chars: shown.split("")

    implicitWidth: line.implicitWidth
    implicitHeight: probe.implicitHeight
    baselineOffset: probe.baselineOffset
    Accessible.role: Accessible.StaticText
    Accessible.name: text

    function number(s) {
        const m = String(s).replace(/[^0-9.\-]/g, "");
        return m === "" ? NaN : parseFloat(m);
    }
    onTextChanged: {
        const a = number(shown), b = number(text);
        // Only digits may roll: when anything else changes (a unit, a sign),
        // the whole new reading is simply there.
        const same = String(shown).replace(/[0-9]/g, "") === String(text).replace(/[0-9]/g, "");
        direction = !same || isNaN(a) || isNaN(b) || a === b ? 0 : (b > a ? 1 : -1);
        shown = text;
    }

    Label {
        id: probe
        visible: false
        text: "0"
        elide: Text.ElideNone
        font.features: {
            "tnum": 1
        }
    }

    Row {
        id: line
        Repeater {
            model: root.chars.length
            delegate: Item {
                id: slot
                required property int index
                readonly property string ch: root.chars[index] || ""
                property string was: ch
                width: now.implicitWidth
                height: root.implicitHeight
                clip: true

                onChChanged: {
                    const digits = /[0-9]/.test(ch) && /[0-9]/.test(was);
                    if (digits && root.direction !== 0 && !Theme.reducedMotion && ch !== was) {
                        before.text = was;
                        const d = root.direction * height;
                        before.y = 0;
                        now.y = d;
                        out.from = 0;
                        out.to = -d;
                        come.from = d;
                        come.to = 0;
                        out.restart();
                        come.restart();
                    } else {
                        out.stop();
                        come.stop();
                        before.text = "";
                        now.y = 0;
                    }
                    was = ch;
                }

                Label {
                    id: before
                    font: probe.font
                    color: root.color
                    elide: Text.ElideNone
                    text: ""
                }
                Label {
                    id: now
                    font: probe.font
                    color: root.color
                    elide: Text.ElideNone
                    text: slot.ch
                }
                YAnimator {
                    id: out
                    target: before
                    duration: Theme.roll
                    easing.type: Easing.OutCubic
                }
                YAnimator {
                    id: come
                    target: now
                    duration: Theme.roll
                    easing.type: Easing.OutCubic
                }
            }
        }
    }
}
