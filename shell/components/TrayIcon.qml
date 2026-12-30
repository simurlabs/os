import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Widgets
import qs.services
import "TrayLook.js" as TrayLook

// One app's icon in the tray (ADR 0374). Never the missing-icon
// checkerboard: an icon name the theme does not have is drawn from the
// app's desktop entry, else as any program's icon. An icon drawn in one
// colour (a white or black "panel" icon, as Telegram's) is drawn in the
// theme's text colour, so it is seen on a light bar and a dark one; a
// coloured icon keeps its colours. The test is made once per icon, on a
// small offscreen canvas, never per frame.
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
    readonly property string shown: TrayLook.pick(root.source, n => Quickshell.iconPath(n, true) !== "", root.entryIcon, n => Quickshell.iconPath(n))
    // Set by the probe once the icon is read.
    property bool oneColour: false
    onShownChanged: {
        root.oneColour = false;
        probe.look();
    }

    IconImage {
        id: icon
        anchors.centerIn: parent
        implicitSize: root.size
        source: root.shown
        visible: !root.oneColour
    }
    // The one-colour icon as a mask: its shape in the text colour.
    ShaderEffectSource {
        id: shape
        sourceItem: icon
        hideSource: root.oneColour
        visible: false
        live: true
    }
    Rectangle {
        objectName: "trayTint"
        anchors.fill: icon
        visible: root.oneColour
        color: Theme.text
        layer.enabled: root.oneColour
        layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: shape
            maskThresholdMin: 0.3
            maskSpreadAtMin: 0.3
        }
    }

    // Reads the icon's pixels once (24 x 24 is enough to tell). It stays
    // visible, as a hidden canvas is never painted, but draws nothing on
    // screen: it is see-through and outside the cell.
    Canvas {
        id: probe
        objectName: "trayProbe"
        x: -1000
        width: 24
        height: 24
        opacity: 0.001
        enabled: false
        property string reading: ""
        function look() {
            // Let go of the picture read before: a tray icon that changes
            // (a counter, an animation) sends a new one each time.
            if (probe.reading !== "" && probe.reading !== root.shown)
                probe.unloadImage(probe.reading);
            probe.reading = root.shown;
            if (root.shown === "")
                return;
            if (probe.isImageLoaded(root.shown))
                probe.requestPaint();
            else
                probe.loadImage(root.shown);
        }
        onImageLoaded: if (probe.isImageLoaded(probe.reading))
            probe.requestPaint()
        onPaint: {
            const ctx = probe.getContext("2d");
            ctx.clearRect(0, 0, 24, 24);
            if (probe.reading !== root.shown || !probe.isImageLoaded(probe.reading))
                return;
            ctx.drawImage(probe.reading, 0, 0, 24, 24);
            root.oneColour = TrayLook.oneColour(ctx.getImageData(0, 0, 24, 24).data);
        }
    }
    Component.onCompleted: probe.look()
}
