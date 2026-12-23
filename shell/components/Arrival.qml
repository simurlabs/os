import QtQuick
import qs.services

// ADR 0301: a page arrives in layers. When a panel opens a page, its
// sections (the column's visible parts: the summary, the readings, the
// tools, the list) rise 8 px and fade in one after another, 18 ms apart,
// so the eye reads them in order. Every step is a render-thread animator;
// the whole arrival ends within 150 ms (the fourth section and the ones
// after it start together); nothing moves with reduced motion; a page is
// never touched again once it has arrived. Leaving is the panel's one fade.
// The page waits one frame unseen, so every section starts where the
// layout put it.
Item {
    id: root
    width: 0
    height: 0
    // How far a section rises, how long, and the gap between sections.
    readonly property int rise: 8
    readonly property int stagger: 18
    readonly property int staggered: 3
    readonly property int length: Theme.reducedMotion ? 0 : 96

    // play(page): called when the page is made, before it is drawn. The
    // page waits unseen for its first laid-out frame, then its column's
    // sections (its visible parts) arrive in turn.
    property Item page: null
    function play(item) {
        stop();
        if (!item || Theme.reducedMotion)
            return;
        page = item;
        item.opacity = 0;
        waiting = true;
    }
    property bool waiting: false
    Connections {
        target: root.waiting ? root.Window.window : null
        ignoreUnknownSignals: true
        function onFrameSwapped() {
            root.waiting = false;
            root.begin();
        }
    }
    function begin() {
        const item = page;
        if (!item)
            return;
        let col = null;
        for (const c of item.children)
            if (c.spacing !== undefined && c.children.length > 1) {
                col = c;
                break;
            }
        let i = 0;
        if (col)
            for (const c of col.children)
                if (c.visible && c.height > 0 && c.opacity === 1 && i < steps.length)
                    steps[i++].take(c);
        item.opacity = 1;
    }
    function stop() {
        waiting = false;
        if (page)
            page.opacity = 1;
        for (const s of steps)
            s.finish();
    }
    readonly property var steps: [s0, s1, s2, s3, s4, s5, s6, s7]

    // One section's arrival: after its turn, it fades in as it rises.
    component Step: Item {
        id: step
        required property int index
        property Item part: null
        function take(item) {
            part = item;
            const y = item.y;
            item.opacity = 0;
            lift.from = y + root.rise;
            lift.to = y;
            run.restart();
        }
        function finish() {
            if (run.running)
                run.complete();
        }
        SequentialAnimation {
            id: run
            PauseAnimation {
                duration: Math.min(step.index, root.staggered) * root.stagger
            }
            ParallelAnimation {
                OpacityAnimator {
                    target: step.part
                    from: 0
                    to: 1
                    duration: root.length
                    easing.type: Easing.OutCubic
                }
                YAnimator {
                    id: lift
                    target: step.part
                    duration: root.length
                    easing.type: Easing.OutCubic
                }
            }
            ScriptAction {
                script: {
                    if (step.part)
                        step.part.opacity = 1;
                    step.part = null;
                }
            }
        }
    }
    Step {
        id: s0
        index: 0
    }
    Step {
        id: s1
        index: 1
    }
    Step {
        id: s2
        index: 2
    }
    Step {
        id: s3
        index: 3
    }
    Step {
        id: s4
        index: 4
    }
    Step {
        id: s5
        index: 5
    }
    Step {
        id: s6
        index: 6
    }
    Step {
        id: s7
        index: 7
    }
}
