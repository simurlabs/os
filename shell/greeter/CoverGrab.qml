import QtQuick
import "Zafaran.js" as Z
import "Handoff.js" as H

// The login screen makes the desktop's cover's first frame while it waits
// for the password (ADR 0079): two pictures of CoverScene, drawn by this
// screen's own renderer at this screen's size and pixel ratio, never shown
// here (they are made from invisible items):
//   cover-KEY.ppm  the whole screen, the track empty;
//   strip-KEY.ppm  the track's one row, the track full (its fill).
// KEY is Handoff.coverKey: the screen's size, its pixel ratio and the
// version of everything the picture is drawn from, so a picture is only
// ever shown on the screen and by the code it was made for. The desktop's
// cover (HandoffCover.qml) shows them instead of drawing the bird again:
// its first frame is one plain texture, the same pixels (tests/cover_test.sh).
//
// Nothing of the person is in them: they are drawn from a scene that has
// no field, no feathers and no text (CoverScene.qml), not from this screen.
// PPM: no alpha (the cover's texture is opaque, so it is drawn without
// blending), nothing to inflate when the desktop reads it. Each is written
// under a part- name first and renamed (made(), Greeter.qml), the strip
// last, so a strip on disk means both are whole.
Item {
    id: grab

    // Where (Handoff.coverDir), and the screen it is for: its logical size
    // and pixel ratio. Made only once this item is that size (a window
    // that is not yet laid out over the whole screen makes nothing).
    property string dir: H.coverDir
    property real screenWidth: 0
    property real screenHeight: 0
    property real ratio: 1
    property int motion: 160
    // ADR 0358: the login screen's tint and its Simurgh SVGs (Greeter.qml).
    property var tint: Z.tint("")
    property string mark: "art/simurgh.svg"
    property string giltMark: "art/gilt.svg"
    // Both scenes whole (a tinted halo is painted a moment after it loads).
    readonly property bool ready: wholeScene.ready && stripScene.ready
    readonly property string key: H.coverKey(screenWidth, screenHeight, ratio, tint)

    // ok: both written under their part- names; parts and finals: the
    // renames to do, in order (the cover first, the strip last).
    signal made(bool ok, var parts, var finals)

    readonly property var layout: Z.layout(width, height)
    readonly property var row: H.stripRect(width, layout)

    Item {
        id: whole
        opacity: 0
        anchors.fill: parent
        CoverScene {
            id: wholeScene
            anchors.fill: parent
            motion: grab.motion
            progress: 0
            tint: grab.tint
            mark: grab.mark
            giltMark: grab.giltMark
        }
    }
    Item {
        id: strip
        opacity: 0
        x: grab.row.x
        y: grab.row.y
        width: grab.row.width
        height: grab.row.height
        CoverScene {
            id: stripScene
            x: -strip.x
            y: -strip.y
            width: grab.width
            height: grab.height
            motion: grab.motion
            progress: 1
            tint: grab.tint
            mark: grab.mark
            giltMark: grab.giltMark
        }
    }

    property bool started: false
    function make() {
        if (started || !ready || screenWidth <= 0 || screenHeight <= 0 || row.width <= 0
            || Math.round(width) !== Math.round(screenWidth) || Math.round(height) !== Math.round(screenHeight))
            return;
        started = true;
        const f = H.coverFiles(dir, key);
        whole.grabToImage(function (w) {
            if (!w.saveToFile(f.partPicture)) {
                grab.made(false, [], []);
                return;
            }
            strip.grabToImage(function (s) {
                const ok = s.saveToFile(f.partStrip);
                grab.made(ok, ok ? [f.partPicture, f.partStrip] : [], ok ? [f.picture, f.strip] : []);
            });
        });
    }
    // Once it has its size (the window's, after its first configure).
    onWidthChanged: Qt.callLater(make)
    onHeightChanged: Qt.callLater(make)
    onKeyChanged: Qt.callLater(make)
    onReadyChanged: Qt.callLater(make)
    Component.onCompleted: Qt.callLater(make)
}
