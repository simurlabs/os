//@ pragma UseQApplication
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Polkit
import qs.services
import qs.bar
import qs.panels
import qs.greeter
import qs.launcher
import qs.launcher.appearance
import qs.launcher.system

// Simurvan shell: the Project Rail, the bar, the panels and the menu.
// Installed read-only at /usr/share/simurvan/shell, one directory per
// part: bar/ (the bar, its tray, the rail), launcher/ (the menu, one folder
// per menu page), panels/ (the panel, one folder per page; ADR 0352),
// greeter/ (the login screen), services/, components/, settings/ (the
// system layer of bar.json and panels.json; services/Layers.qml reads them
// with /etc/simurvan and ~/.config/simurvan on top, ADR 0028).
// Started by Hyprland (/usr/share/simurvan/hypr/autostart.lua):
//   qs -p /usr/share/simurvan/shell
// Keyboard entry points are IPC calls bound in Hyprland:
//   qs -p /usr/share/simurvan/shell ipc call shell toggle wifi
ShellRoot {
    id: shellRoot

    // Tests only (ADR 0036): with this file the shell runs and shows no
    // island and no rail, as on a GPU whose buffers Hyprland cannot show;
    // /usr/share/simurvan/bin/shell-watch must then say so and restart it.
    // Nothing creates it outside the ISO E2E test (an empty file: `loaded`,
    // not its text, says it is there). A binding, so it is read while the
    // shell's objects are made, before the Variants below make an island
    // or a rail: decided later (Component.onCompleted), they were made
    // first and Quickshell still gave them windows, a flash of both that
    // shell-watch could see (blockLoading: text() reads the file now).
    readonly property bool drawNothing: {
        drawNothingFile.text();
        return drawNothingFile.loaded;
    }
    FileView {
        id: drawNothingFile
        path: "/etc/simurvan/e2e/shell-draws-nothing"
        blockLoading: true
        printErrors: false
    }

    // ADR 0333: the bar first. The surfaces that are not on the screen when
    // the session starts (the panels, the menu, the Themes and Fingerprint
    // rooms, the OSD, the notification cards, the drive and password asks)
    // are made once the island and the rail have drawn their first frame on
    // every screen, so nothing they cost comes before the bar, on any
    // start, warm or cold. Made once and kept, as before: every open is as
    // fast as it was (ADR 0266). Should the bar not draw (drawNothing, a
    // compositor that never swaps), they are made after Ui.restLimit all
    // the same. What asked for one of them before then (a key, an IPC
    // call, a notification) is held by its service and shown once it is
    // made.
    readonly property bool rest: Ui.restMade

    // ADR 0074: the wallpaper, then the island and the rail, all made at
    // once under the desktop's cover (greeter/HandoffCover.qml), which
    // fades to them together when every one is on every screen.
    Variants {
        model: Quickshell.screens
        Wallpaper {}
    }
    Variants {
        model: shellRoot.drawNothing ? [] : Quickshell.screens
        Bar {}
    }
    Variants {
        model: shellRoot.drawNothing ? [] : Quickshell.screens
        Rail {}
    }
    Variants {
        model: shellRoot.rest ? Quickshell.screens : []
        Panel {}
    }
    Variants {
        model: shellRoot.rest ? Quickshell.screens : []
        Launcher {}
    }
    // ADR 0251: the Themes room, made once per screen like the menu.
    Variants {
        model: shellRoot.rest ? Quickshell.screens : []
        ThemeRoom {}
    }
    // ADR 0405, 0410: the wallpaper changer, made when it opens, on the
    // screen in use, and let go when it closes: at rest it holds no
    // surface and no picture.
    Variants {
        model: shellRoot.rest ? Quickshell.screens : []
        Scope {
            id: wallpaperScreen
            required property var modelData
            LazyLoader {
                active: Ui.wallpapersOpen && Ui.onScreen(wallpaperScreen.modelData)
                WallpaperRoom {
                    modelData: wallpaperScreen.modelData
                }
            }
        }
    }
    // ADR 0325: the Fingerprint room, made once per screen like the Themes room.
    Variants {
        model: shellRoot.rest ? Quickshell.screens : []
        FingerprintRoom {}
    }
    // ADR 0193: what a key just changed, for a moment.
    Variants {
        model: shellRoot.drawNothing || !shellRoot.rest ? [] : Quickshell.screens
        Osd {}
    }
    // ADR 0370: the layout switch (SUPER+Y), on the screen in use.
    Variants {
        model: shellRoot.drawNothing || !shellRoot.rest ? [] : Quickshell.screens
        LayoutSwitch {}
    }
    // ADR 0194: notification cards, in the corner on the bar's side.
    Variants {
        model: shellRoot.drawNothing || !shellRoot.rest ? [] : Quickshell.screens
        Toasts {}
    }
    // ADR 0318: a locked drive asks for its passphrase.
    Variants {
        model: shellRoot.drawNothing || !shellRoot.rest ? [] : Quickshell.screens
        DriveAsk {}
    }
    // ADR 0323: the shell is the session's polkit agent: a program that
    // asks for an administrator's password gets the shell's own card on the
    // screen in use. Should the shell not become the agent (another agent
    // holds the session), hyprpolkitagent is started in its place, so a
    // password is never asked for with no one to ask it.
    // A shell that runs but draws nothing is told so by its watchdog
    // (bin/shell-watch, IPC polkitAway): it gives up being the agent, so
    // a password is never asked for on a card no one can see.
    property bool polkitHere: true
    Loader {
        id: polkit
        active: shellRoot.polkitHere
        sourceComponent: PolkitAgent {}
    }
    Timer {
        interval: 5000
        running: !shellRoot.drawNothing && shellRoot.polkitHere
        onTriggered: if (!polkit.item || !polkit.item.isRegistered)
            polkitFallback.running = true
    }
    Process {
        id: polkitFallback
        command: ["systemctl", "--user", "start", "hyprpolkitagent"]
    }
    Variants {
        model: shellRoot.drawNothing || !shellRoot.rest ? [] : Quickshell.screens
        PolkitAsk {
            flow: polkit.item ? polkit.item.flow : null
        }
    }
    // ADR 0338: the update's own window, on the screen in use.
    Variants {
        model: shellRoot.drawNothing || !shellRoot.rest ? [] : Quickshell.screens
        UpdateWindow {}
    }
    HandoffCover {}

    IpcHandler {
        target: "shell"

        // A page of Ui.pages: wifi, bluetooth, sound, display, battery,
        // calendar, power, keys, project, keyboard, media, notifications.
        function toggle(page: string): void { Ui.toggle(page); Ui.keysShown = true; }
        // The Simurvan menu (ADR 0188).
        function launcher(): void { Ui.launcher(); }
        // ADR 0323: give up being the polkit agent (the watchdog, when the
        // shell draws nothing); hyprpolkitagent asks instead.
        function polkitAway(): void {
            shellRoot.polkitHere = false;
            polkitFallback.running = true;
        }
        // Be the agent again (the watchdog, once it has stopped the agent
        // that stood in): the agent is made afresh and registers.
        function polkitBack(): void {
            shellRoot.polkitHere = false;
            Qt.callLater(() => shellRoot.polkitHere = true);
        }
        // A page inside the menu: appearance (ADR 0195).
        // The pickers, Clipboard, Emoji and Symbols, open alone, without
        // the menu (ADR 0330, 0342); the same key again closes them.
        function menu(page: string): void {
            // The switches and the tools live in the Shelf (ADR 0341).
            if (page === "switches" || page === "tools") {
                Ui.openShelf(Ui.screenInUse(), true);
                return;
            }
            const alone = page === "clipboard" || page === "emoji" || page === "symbols";
            if (alone && Ui.launcherOpen && Ui.menuAlone && Ui.menuPage === page) {
                Ui.launcherOpen = false;
                return;
            }
            Ui.page = "";
            const group = Menu.groups.some(g => g[0] === page);
            // The page first: a group then opens its tab's own page (System,
            // Install) with the menu open too (review on #400).
            Ui.menuPage = group ? "" : page;
            // Asked again with the menu open, the same group still opens.
            Ui.menuGroup = "";
            Ui.menuGroup = group ? page : "";
            Ui.menuAlone = alone;
            Ui.launcherOpen = true;
        }
        // The Shelf (ADR 0341): SUPER+Comma, on the screen in use; the
        // same key again closes it.
        function shelf(): void { Ui.toggleShelf(Ui.screenInUse()); }
        // Bar mode (ADR 0190): every bar cell answers to its letter.
        function barmode(): void { Ui.toggleBarMode(); }
        // Where the bar sits (ADR 0191): top or bottom.
        function bar(edge: string): void { Ui.setBarEdge(edge); }
        function open(page: string): void { Ui.open(page); Ui.keysShown = true; }
        function close(): void { Ui.close(); Ui.switcher = false; }
        // The page open now, "" when none: what a key just opened, read
        // back by scripts and the installed system's test (ADR 0228).
        function page(): string { return Ui.page; }
        function projects(): void { Ui.toggleSwitcher(); }
        // The Themes room (ADR 0251).
        function themes(): void { Ui.themes(); }
        // The wallpaper changer (ADR 0405).
        function wallpapers(): void { Ui.wallpapers(); }
        // The notification centre (ADR 0194).
        function notifications(): void { Ui.toggle("notifications"); Ui.keysShown = true; }
        function focus(): void { Focus.toggle(); }
        // Brightness in percent, the OSD showing it (keys, scripts).
        function brightness(percent: int): void { Status.setBrightness(Math.max(1, Math.min(100, percent))); }
    }

    // What the bar draws, and the notification server, from the start: the
    // bar's first frame needs them (ADR 0333).
    Component.onCompleted: {
        // ADR 0351: the installed shell never reloads its files by itself.
        // pacman replaces them one at a time; a reload between two finds
        // a type missing and shows an error. After an update the shell
        // starts again once, on every new file (shell-after-update).
        if (Quickshell.shellDir.startsWith("/usr/"))
            Quickshell.watchFiles = false;
        Theme.ready;
        Status.online;
        Layers.bar;
        Notifications.unread;
    }
    // The services that work while nothing of theirs is on the screen,
    // started with the rest of the shell, right after the bar's first
    // frame (ADR 0333), never before it.
    onRestChanged: if (rest) {
        Menu.items;
        // "100% once" puts the limit back by itself (ADR 0278).
        ChargeOnce.active;
        // The Wi-Fi traffic is read from the start (ADR 0271), so the
        // panel's graph is already the last 40 s when it opens.
        Net.device;
        // The Bluetooth pairing agent runs from the start (ADR 0264): a
        // phone can ask to pair while no panel is open.
        BtAgent.ready;
        // Drives plugged in are mounted from the start (ADR 0316).
        Drives.ready;
        // Sign-in pages are watched from the start (ADR 0331): a network
        // joined before the Wi-Fi panel ever opens is still said, once.
        Portal.checking;
        // Copies are kept from the start (ADR 0329), so SUPER+V already
        // holds what was copied before the menu ever opened.
        Clipboard.ready;
    }
}
