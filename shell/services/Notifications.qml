pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Services.Notifications
import "Notify.js" as Notify

// Notifications (ADR 0194): the shell is the desktop's notification
// service. Cards on the bar's side (bar/Toasts.qml), the centre
// (panels/notifications/NotificationsPage.qml, SUPER+CTRL+I) and the bar's bell
// read this one list. mako stays installed: D-Bus starts it when a
// notification comes and the shell is not running, and the shell takes the
// service back from it when it starts.
//
// One switch for do not disturb, Status.dnd (`simurvan dnd`), so the bar,
// the menu, the shell and mako agree. Quiet hours (a daily window) and an
// app filling the screen hold cards too; held cards go to the centre,
// unread, and a critical one always shows.
//
// ADR 0225: do not disturb may end by itself (an hour on, or the morning):
// the end is kept here with the history, one Timer waits for it and turns
// Status.dnd off, and nothing polls. Turning do not disturb off anywhere
// else (the bar, the menu, `simurvan dnd`) forgets a pending end. Apps the
// person muted send their cards straight to the centre, still counted; a
// critical one still shows.
Singleton {
    id: root

    // Every notification, newest first: { key, app, icon, image, summary,
    // body, html, urgency, time, read, transient, codes, actions:
    // [{ id, text }], reply (placeholder or ""), live }.
    property var rows: []
    // The keys of the cards showing now, newest first.
    property var cards: []
    readonly property int unread: rows.filter(r => !r.read).length
    readonly property int max: 100

    // Quiet hours: { on, from, to } ("HH:MM"), kept with the history.
    property bool scheduleOn: false
    property string scheduleFrom: "22:00"
    property string scheduleTo: "07:00"

    // Apps muted by the person (ADR 0225), by name, kept with the history.
    property var muted: []
    function isMuted(app) {
        return Notify.isMuted(root.muted, app);
    }
    function toggleMute(app) {
        root.muted = Notify.toggleMuted(root.muted, app);
        save.restart();
        return root.isMuted(app);
    }

    // Do not disturb until (ADR 0225): when it ends (ms since the epoch, 0
    // for no end) and which timed choice set it ("hour" or "morning").
    property double dndUntil: 0
    property string dndChoice: ""
    // When the shell itself last turned it: the status stream may still
    // say the old value for a moment, and that is not the person.
    property double dndSetAt: 0
    // "off", "hour", "morning" or "on".
    function setDndFor(choice) {
        const end = Notify.dndEnd(choice, Date.now(), { on: root.scheduleOn, to: root.scheduleTo });
        root.dndSetAt = Date.now();
        root.dndUntil = end > 0 ? end : 0;
        root.dndChoice = end > 0 ? choice : "";
        if ((end >= 0) !== (Status.dnd === true))
            Status.setDnd(end >= 0);
        root.armDndEnd();
        save.restart();
    }
    function clearDndEnd() {
        if (root.dndUntil === 0 && root.dndChoice === "") return;
        root.dndUntil = 0;
        root.dndChoice = "";
        dndTimer.stop();
        save.restart();
    }
    // Wait for the end with one Timer. A machine that slept past it ends
    // it the next time the centre opens or a notification comes.
    function armDndEnd() {
        dndTimer.stop();
        if (root.dndUntil <= 0) return;
        const left = root.dndUntil - Date.now();
        if (left <= 0) { root.endDnd(); return; }
        dndTimer.interval = Math.min(left, 86400000);
        dndTimer.start();
    }
    function checkDndEnd() {
        if (root.dndUntil > 0 && Date.now() >= root.dndUntil) root.endDnd();
    }
    function endDnd() {
        root.dndUntil = 0;
        root.dndChoice = "";
        root.dndSetAt = Date.now();
        if (Status.dnd !== false) Status.setDnd(false);
        save.restart();
    }
    Timer { id: dndTimer; repeat: false; onTriggered: root.armDndEnd() }
    Connections {
        target: Status
        function onDndChanged() {
            if (Status.dnd === false && Date.now() - root.dndSetAt > 5000)
                root.clearDndEnd();
        }
    }

    // The Notification objects still open, by key: what actions and
    // replies are sent to. Not a property: nothing binds to it.
    readonly property var live: ({})
    property int next: 1

    // An app fills the screen in use.
    readonly property bool fullscreen: !!(Hyprland.focusedWorkspace && Hyprland.focusedWorkspace.hasFullscreen)

    function minutesNow() {
        const d = new Date();
        return d.getHours() * 60 + d.getMinutes();
    }
    function quietReason(row) {
        return Notify.quietReason(row, {
            dnd: Status.dnd === true,
            scheduleOn: root.scheduleOn,
            from: root.scheduleFrom,
            to: root.scheduleTo,
            now: root.minutesNow(),
            fullscreen: root.fullscreen,
            muted: root.muted
        });
    }
    // Quiet now, for the centre's header and the bar's bell.
    readonly property string quiet: {
        clock.tick;
        return root.quietReason({ urgency: 1 });
    }
    // Re-read the schedule each minute.
    QtObject { id: clock; property int tick: 0 }
    Timer { interval: 60000; repeat: true; running: root.scheduleOn; onTriggered: clock.tick++ }

    // ---------------------------------------------------- the service
    // mako may hold org.freedesktop.Notifications: D-Bus started it while
    // the shell was away (shell-watch's own notice comes that way while it
    // restarts the shell). The shell takes the service over only once mako
    // shows nothing, so a notice on the screen is never lost; until then it
    // asks again every 20 s.
    Process {
        id: takeover
        running: true
        command: ["sh", "-c", "out=$(makoctl list 2>/dev/null) || exit 0; "
            + "if printf '%s' \"$out\" | grep -qE '\"summary\"|^Notification [0-9]+:'; then exit 1; fi; "
            + "pkill -x mako; exit 0"]
        onExited: code => {
            if (code === 0) server.active = true;
            else retake.start();
        }
    }
    Timer { id: retake; interval: 20000; onTriggered: takeover.running = true }
    LazyLoader {
        id: server
        active: false
        NotificationServer {
            keepOnReload: true
            persistenceSupported: true
            bodySupported: true
            bodyMarkupSupported: true
            bodyHyperlinksSupported: true
            bodyImagesSupported: false
            actionsSupported: true
            actionIconsSupported: false
            imageSupported: true
            inlineReplySupported: true
            onNotification: n => root.take(n)
        }
    }

    function snapshot(n, key) {
        const actions = [];
        for (const a of n.actions) {
            if (a.identifier === "default") continue;
            actions.push({ id: a.identifier, text: a.text });
        }
        const hasDefault = n.actions.some(a => a.identifier === "default");
        return {
            key: key,
            app: n.appName || "Notification",
            icon: n.appIcon || n.desktopEntry || "",
            image: Notify.safeImage(n.image || ""),
            summary: n.summary || "",
            body: n.body || "",
            html: Notify.bodyHtml(n.body || ""),
            text: Notify.plain(n.body || ""),
            urgency: n.urgency === NotificationUrgency.Critical ? 2 : (n.urgency === NotificationUrgency.Low ? 0 : 1),
            expire: n.expireTimeout > 0 ? n.expireTimeout : -1,
            time: Date.now(),
            read: false,
            transient: n.transient,
            codes: Notify.codes(n.summary || "", n.body || ""),
            actions: actions,
            hasDefault: hasDefault,
            reply: n.hasInlineReply ? (n.inlineReplyPlaceholder || "Reply") : "",
            live: true
        };
    }

    function take(n) {
        n.tracked = true;
        root.checkDndEnd();
        const key = root.next++;
        const row = root.snapshot(n, key);
        // The same message twice in a moment: keep the newer object, one card.
        const top = root.rows.length > 0 ? root.rows[0] : null;
        if (top && Notify.sameAs(top, row)) {
            const old = root.live[top.key];
            delete root.live[top.key];
            if (old) old.dismiss();
            row.key = top.key;
            root.live[row.key] = n;
            root.replace(row.key, row);
        } else {
            root.live[key] = n;
            const cards = root.quietReason(row) === "" ? [key].concat(root.cards) : root.cards;
            // Past the history's limit the oldest rows go, and their cards
            // and live notifications with them (ADR 0335: cards stay until
            // closed, so a card may outlive a hundred newer rows).
            const t = Notify.trimRows([row].concat(root.rows), cards, root.max);
            // A row that left the history has expired: its sender is told so.
            for (const g of t.gone) {
                const o = root.live[g];
                delete root.live[g];
                if (o) o.expire();
            }
            root.rows = t.rows;
            root.cards = t.cards;
        }
        // A sender may change a notification in place (replaces_id).
        const k = row.key;
        const refresh = () => {
            if (root.live[k] !== n) return;
            const r = root.snapshot(n, k);
            const was = root.find(k);
            if (was) { r.time = was.time; r.read = was.read; }
            root.replace(k, r);
        };
        n.summaryChanged.connect(refresh);
        n.bodyChanged.connect(refresh);
        n.actionsChanged.connect(refresh);
        n.closed.connect(reason => root.closedBySender(k, n));
        save.restart();
    }

    function find(key) {
        return root.rows.find(r => r.key === key) || null;
    }
    function replace(key, row) {
        root.rows = root.rows.map(r => r.key === key ? row : r);
    }

    // The sender or the user closed it: its card goes, its actions go; the
    // centre keeps the words until cleared.
    function closedBySender(key, n) {
        if (root.live[key] !== n) return;
        delete root.live[key];
        root.cards = root.cards.filter(c => c !== key);
        root.rows = root.rows.map(r => r.key === key ? Object.assign({}, r, { live: false, actions: [], reply: "", hasDefault: false }) : r);
    }

    // ---------------------------------------------------- what a person does
    // A card's time ran out: it goes to the centre, still unread.
    function expireCard(key) {
        root.cards = root.cards.filter(c => c !== key);
    }
    // Closed: gone from the screen and the centre.
    function dismiss(key) {
        const n = root.live[key];
        delete root.live[key];
        root.cards = root.cards.filter(c => c !== key);
        root.rows = root.rows.filter(r => r.key !== key);
        if (n) n.dismiss();
        save.restart();
    }
    function dismissApp(app) {
        for (const r of root.rows.filter(r => r.app === app)) root.dismiss(r.key);
    }
    function clearAll() {
        for (const k of Object.keys(root.live)) {
            const n = root.live[k];
            delete root.live[k];
            if (n) n.dismiss();
        }
        root.cards = [];
        root.rows = [];
        save.restart();
    }
    function markRead(key) {
        root.rows = root.rows.map(r => r.key === key && !r.read ? Object.assign({}, r, { read: true }) : r);
        save.restart();
    }
    function markAllRead() {
        if (root.unread === 0) return;
        root.rows = root.rows.map(r => r.read ? r : Object.assign({}, r, { read: true }));
        save.restart();
    }
    // The card's own click: the sender's default action, then it is read.
    function activate(key) {
        const n = root.live[key];
        if (n) {
            const d = n.actions.find(a => a.identifier === "default");
            if (d) d.invoke();
        }
        root.markRead(key);
        root.expireCard(key);
    }
    function invoke(key, id) {
        const n = root.live[key];
        if (!n) return;
        const a = n.actions.find(a => a.identifier === id);
        if (a) a.invoke();
        root.markRead(key);
        root.expireCard(key);
    }
    function reply(key, text) {
        const n = root.live[key];
        if (!n || !n.hasInlineReply || text.trim() === "") return;
        n.sendInlineReply(text);
        root.markRead(key);
        root.expireCard(key);
    }
    // A code goes to the clipboard; the card says it is copied. The
    // clipboard's history keeps it as a secret (ADR 0334): masked, never
    // written down, gone after a minute, as a code should be. It reaches
    // wl-copy through standard input, as every copy of the Clipboard's
    // does, never as an argument, which every account on the machine can
    // read for as long as wl-copy serves it (ADR 0379).
    property string copied: ""
    function copy(text) {
        Clipboard.expectCode(text);
        Clipboard.copy({ type: "text", mime: "text/plain;charset=utf-8", text: String(text) });
        root.copied = text;
        copiedReset.restart();
    }
    Timer { id: copiedReset; interval: 2000; onTriggered: root.copied = "" }
    function openLink(url) {
        const u = Notify.safeUrl(url);
        if (u !== "") Qt.openUrlExternally(u);
    }

    function setSchedule(on, from, to) {
        if (Notify.minutesOf(from) < 0 || Notify.minutesOf(to) < 0) return;
        root.scheduleOn = on;
        root.scheduleFrom = from;
        root.scheduleTo = to;
        clock.tick++;
        save.restart();
    }

    // ---------------------------------------------------- kept on disk
    // ~/.local/state/simurvan/notifications.json: the quiet hours and the
    // centre's last 100 (never a transient one, never one with a code).
    readonly property string stateFile: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/simurvan/notifications.json"
    property bool loaded: false
    FileView {
        id: store
        path: root.stateFile
        printErrors: false
        atomicWrites: true
        onLoaded: root.load(text())
        onLoadFailed: root.loaded = true
    }
    function load(text) {
        try {
            const o = JSON.parse(text);
            if (o && o.schedule) {
                root.scheduleOn = o.schedule.on === true;
                if (Notify.minutesOf(o.schedule.from) >= 0) root.scheduleFrom = o.schedule.from;
                if (Notify.minutesOf(o.schedule.to) >= 0) root.scheduleTo = o.schedule.to;
            }
            if (o && Array.isArray(o.muted))
                root.muted = o.muted.filter(a => typeof a === "string" && a !== "").slice(0, 200);
            if (o && o.dnd && Number(o.dnd.until) > 0) {
                root.dndUntil = Number(o.dnd.until);
                root.dndChoice = o.dnd.choice === "morning" ? "morning" : "hour";
                root.armDndEnd();
            }
            if (o && Array.isArray(o.history)) {
                const old = o.history.slice(0, root.max).map(r => ({
                    key: root.next++,
                    app: String(r.app || "Notification"),
                    icon: String(r.icon || ""),
                    image: "",
                    summary: String(r.summary || ""),
                    body: String(r.body || ""),
                    html: Notify.bodyHtml(r.body || ""),
                    text: Notify.plain(r.body || ""),
                    urgency: r.urgency === 2 ? 2 : (r.urgency === 0 ? 0 : 1),
                    expire: -1,
                    time: Number(r.time) || 0,
                    read: r.read === true,
                    transient: false,
                    codes: [],
                    actions: [],
                    hasDefault: false,
                    reply: "",
                    live: false
                }));
                root.rows = root.rows.concat(old).slice(0, root.max);
            }
        } catch (e) {}
        root.loaded = true;
    }
    Timer {
        id: save
        interval: 800
        onTriggered: {
            if (!root.loaded) { restart(); return; }
            // The folder is made private first, and the history written
            // only once that has succeeded (Greptile on #463).
            if (privatize.running) { restart(); return; }
            privatize.running = true;
        }
    }
    // The folder for this person alone (0700) and the history file 0600,
    // as the Clipboard's are (ADR 0379): the bodies of the last 100
    // messages are kept in it, and a home that others may enter shows them
    // nothing. A folder that cannot be made private is never written to.
    Process {
        id: privatize
        command: ["sh", "-c", "mkdir -p \"$1\" && chmod 700 \"$1\" && { [ ! -e \"$2\" ] || chmod 600 \"$2\"; }",
            "sh", root.stateFile.replace(/\/[^\/]*$/, ""), root.stateFile]
        onExited: code => {
            if (code === 0) root.writeHistory();
        }
    }
    function writeHistory() {
        store.setText(JSON.stringify({
            schedule: { on: root.scheduleOn, from: root.scheduleFrom, to: root.scheduleTo },
            dnd: { until: root.dndUntil, choice: root.dndChoice },
            muted: root.muted,
            history: Notify.keep(root.rows, root.max)
        }) + "\n");
    }
}
