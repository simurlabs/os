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
// layout put it. A section keeps its own opacity (a muted row stays dimmed)
// and its own position (the layout's).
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
    // The column of sections: one the page names itself
    // (`property Item arrivalSections`), else the tallest column of two or
    // more parts within four levels, looking inside a scroll container (a
    // Flickable's content item): the page's body, never a small group of
    // text inside its headline.
    function sectionsOf(item) {
        if (item.arrivalSections)
            return item.arrivalSections;
        let best = null;
        let level = [item];
        for (let depth = 0; depth < 4 && level.length > 0; depth++) {
            const next = [];
            for (const p of level)
                for (const c of p.children) {
                    if (c.spacing !== undefined && c.children.length > 1 && (!best || c.height > best.height))
                        best = c;
                    next.push(c);
                    if (c.contentItem)
                        next.push(c.contentItem);
                }
            level = next;
        }
        return best;
    }
    function begin() {
        const item = page;
        if (!item)
            return;
        const col = sectionsOf(item);
        const parts = [];
        if (col)
            for (const c of col.children)
                if (c.visible && c.height > 0 && c.opacity > 0)
                    parts.push(c);
        // A step for every section, however many (the set only grows, so
        // steps are made once, not per open): the fourth and the
        // ones after it arrive together, so none comes before an earlier one.
        if (slots.count < parts.length)
            slots.model = parts.length;
        for (let i = 0; i < parts.length; i++)
            slots.itemAt(i).take(parts[i]);
        item.opacity = 1;
    }
    function stop() {
        waiting = false;
        if (page)
            page.opacity = 1;
        for (let i = 0; i < slots.count; i++)
            slots.itemAt(i).finish();
    }

    // One section's arrival: after its turn, it fades in as it rises. The
    // section's own opacity and y are never written: a Binding holds the
    // opacity at 0 and gives the section's own binding or value back when it
    // is done, and the rise is a Translate, so a layout that moves the
    // section meanwhile (history arriving above the controls) is not undone.
    component Step: Item {
        id: step
        required property int index
        property Item part: null
        property bool holding: false
        property real goal: 1
        property var saved: []
        readonly property Translate lift: Translate {}
        function take(item) {
            part = item;
            goal = item.opacity;
            saved = [];
            const t = [];
            for (let k = 0; k < item.transform.length; k++) {
                saved.push(item.transform[k]);
                t.push(item.transform[k]);
            }
            lift.y = root.rise;
            t.push(lift);
            item.transform = t;
            holding = true;
            run.restart();
        }
        function finish() {
            if (run.running)
                run.complete();
        }
        Binding {
            target: step.part
            property: "opacity"
            value: 0
            when: step.holding
            restoreMode: Binding.RestoreBindingOrValue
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
                    to: step.goal
                    duration: root.length
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: step.lift
                    property: "y"
                    to: 0
                    duration: root.length
                    easing.type: Easing.OutCubic
                }
            }
            ScriptAction {
                script: {
                    if (step.part)
                        step.part.transform = step.saved;
                    step.lift.y = 0;
                    step.holding = false;
                    step.part = null;
                }
            }
        }
    }
    Repeater {
        id: slots
        model: 0
        delegate: Step {}
    }
}
