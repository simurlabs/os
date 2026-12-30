import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Widgets
import qs.services
import "TrayLook.js" as TrayLook

// One app's icon in the tray (ADR 0376). Never the missing-icon
// checkerboard: an icon name the theme does not have is drawn from the
// app's desktop entry, else as any program's icon. An icon drawn in one
// colour (a white or black "panel" icon, as Telegram's) is drawn in the
// theme's text colour, so it is seen on a light bar and a dark one; a
// coloured icon keeps its colours.
//
// One canvas does both: it reads the icon's pixels once per icon and,
// for a one-colour icon, paints its shape in the text colour (the
// canvas's "source-in"). A canvas draws on every renderer, the software
// one included, where a shader effect draws nothing; its backing store is
// the window's own pixels, so the shape stays crisp at 125 %, and its
// pixels are read whole at that size.
Item {
    id: root
    // What Quickshell gives for the item: SystemTrayItem.icon.
    property string source: ""
    // Who sent it, to find its desktop entry: the item's id, its title.
    property string appId: ""
    property string title: ""
    property real size: Theme.barIcon
    implicitWidth: size
    implicitHeight: size

    readonly property string entryIcon: {
        // Read again once the desktop entries are loaded: an item that
        // appears at the shell's start finds its entry when they arrive.
        if (DesktopEntries.applications)
            DesktopEntries.applications.values.length;
        const name = TrayLook.themeName(root.source);
        for (const key of [root.appId, name, root.title]) {
            if (!key)
                continue;
            const e = DesktopEntries.heuristicLookup(key);
            if (e && e.icon)
                return e.icon;
        }
        return "";
    }
    // Set when the source drew Quickshell's checkerboard after all (a name
    // in the app's own folder that is not there): the fallbacks are used.
    property bool sourceMissing: false
    // Only an icon name (image://icon/...) can come back as Quickshell's
    // checkerboard; a picture the app sent, or a file, is drawn as sent,
    // however its colours fall.
    property bool mayBePlaceholder: TrayLook.themeName(root.source) !== ""
    onSourceChanged: root.sourceMissing = false
    readonly property string shown: TrayLook.pick(root.sourceMissing ? "" : root.source, n => Quickshell.iconPath(n, true) !== "", root.entryIcon, n => Quickshell.iconPath(n))
    // Set by the canvas once the icon is read.
    property bool oneColour: false
    readonly property color ink: Theme.text
    onShownChanged: {
        root.oneColour = false;
        tint.look();
    }
    onInkChanged: tint.requestPaint()
    // The window's pixels to one of the canvas's (its backing store is that
    // much larger), as a binding: when the window moves to another scale
    // (100 % to 200 %) the icon is painted and read again at the new one.
    readonly property real windowRatio: {
        try {
            const win = root.QsWindow.window;
            if (win && win.devicePixelRatio > 0)
                return win.devicePixelRatio;
        } catch (e) {}
        return Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1;
    }
    onWindowRatioChanged: tint.requestPaint()

    IconImage {
        id: icon
        anchors.centerIn: parent
        implicitSize: root.size
        source: root.shown
        visible: !root.oneColour
    }

    // The icon read, and drawn in the text colour when it is of one colour.
    Canvas {
        id: tint
        objectName: "trayTint"
        x: icon.x
        y: icon.y
        width: root.size
        height: root.size
        // Always shown (a hidden canvas may never be painted); clear
        // unless the icon is of one colour.
        property string reading: ""
        function look() {
            // Let go of the picture read before: a tray icon that changes
            // (a counter, an animation) sends a new one each time.
            if (tint.reading !== "" && tint.reading !== root.shown)
                tint.unloadImage(tint.reading);
            tint.reading = root.shown;
            // Clear what was drawn for the icon before at once.
            tint.requestPaint();
            if (root.shown === "")
                return;
            if (tint.isImageLoaded(root.shown))
                tint.requestPaint();
            else
                tint.loadImage(root.shown);
        }
        onImageLoaded: if (tint.isImageLoaded(tint.reading))
            tint.requestPaint()
        onWidthChanged: requestPaint()
        onPaint: {
            const ctx = tint.getContext("2d");
            const w = tint.width, h = tint.height;
            ctx.reset();
            ctx.clearRect(0, 0, w, h);
            if (tint.reading !== root.shown || !tint.isImageLoaded(tint.reading))
                return;
            // Kept to its shape and centred, as the icon itself is drawn.
            const size = ctx.createImageData(tint.reading);
            const r = TrayLook.fitIn(size ? size.width : 0, size ? size.height : 0, w, h);
            ctx.drawImage(tint.reading, r[0], r[1], r[2], r[3]);
            // Read the whole backing store: at 200 % it is twice as wide
            // and tall as the canvas, and a read of w x h saw a quarter.
            const d = root.windowRatio;
            const read = ctx.getImageData(0, 0, Math.max(1, Math.round(w * d)), Math.max(1, Math.round(h * d)));
            const px = read.data;
            // The checkerboard after all: draw the fallbacks instead.
            if (!root.sourceMissing && root.mayBePlaceholder && TrayLook.checkerboard(px, read.width, read.height)) {
                ctx.clearRect(0, 0, w, h);
                root.sourceMissing = true;
                // A paint asked for during this one is dropped: ask again
                // once it is over, for a fallback already loaded.
                Qt.callLater(tint.requestPaint);
                return;
            }
            const one = TrayLook.oneColour(px);
            if (one) {
                ctx.globalCompositeOperation = "source-in";
                ctx.fillStyle = root.ink;
                ctx.fillRect(0, 0, w, h);
                ctx.globalCompositeOperation = "source-over";
            } else {
                ctx.clearRect(0, 0, w, h);
            }
            root.oneColour = one;
        }
    }
    Component.onCompleted: tint.look()
}
