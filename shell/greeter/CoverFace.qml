import QtQuick
import "Zafaran.js" as Z
import "Handoff.js" as H

// The desktop's cover on one screen (ADR 0074 decision 3, ADR 0079).
//
// When the login screen made a picture of this cover for this screen
// (CoverGrab.qml: drawn by the same renderer, at the same size and ratio,
// from the same scene), the first frame is that picture: one plain
// texture, no image to decode or rasterise, one material, nothing blended;
// the fill from the strip, where CoverScene draws it. The same pixels as
// the cover drawn (tests/cover_test.sh, tolerance 0).
//
// Otherwise (no picture, another screen size or ratio, other code or art,
// a file that is not whole or not the size it must be) the same picture is
// drawn from its parts (CoverScene.qml), as before: slower, never another
// picture. Only the first screen has the bird; the others are the night.
// The caller says whether the strip is on disk (found) and that it looked
// (decided); HandoffCover.qml looks with a FileView.
//
// The pictures are written by the user `greeter`, so they are read only as
// the checked copy bin/session makes in the person's runtime directory
// (SIMURVAN_COVER_DIR; audit UI-4, ADR 0133): whole binary PPMs of at most
// 128 MiB, which the greeter can no longer change. They are decoded on the
// GUI thread before the first frame, as ADR 0079 decides: decoding a PPM
// of the screen's size is a copy, and a first frame that waited for a
// thread would be the drawn cover instead.
Item {
    id: face

    property real screenWidth: width
    property real screenHeight: height
    property real ratio: 1
    property bool primary: true
    property string dir: H.coverDir
    property bool found: false
    property bool decided: false
    property real progress: 0
    property int motion: 160
    // ADR 0358: the login screen's tint and Simurgh SVGs (AccentRecord.qml),
    // for the cover drawn when there is no picture.
    property var tint: Z.tint("")
    property string mark: "art/simurgh.svg"
    property string giltMark: "art/gilt.svg"
    // The login screen's pictures were made in another tint than the one
    // worn now (a theme changed before logout): drawn instead.
    property bool stale: false

    readonly property var files: H.coverFiles(dir, H.coverKey(screenWidth, screenHeight, ratio, tint))
    readonly property var pixels: H.coverPixels(screenWidth, screenHeight, ratio)
    readonly property var row: H.stripRect(screenWidth, Z.layout(screenWidth, screenHeight))
    readonly property bool shown: primary && !stale && picture.status === Image.Ready && strip.status === Image.Ready
        && picture.sourceSize.width === pixels.width && picture.sourceSize.height === pixels.height
        && strip.sourceSize.width === Math.round(row.width * ratio) && strip.sourceSize.height === Math.round(ratio)

    Image {
        id: picture
        visible: face.shown
        width: face.screenWidth
        height: face.screenHeight
        source: face.primary && face.found ? "file://" + face.files.picture : ""
        asynchronous: false
        cache: false
        smooth: false
    }
    Item {
        visible: face.shown
        x: face.row.x
        y: face.row.y
        width: Math.round(face.row.width * face.progress)
        height: 1
        clip: true
        Behavior on width { enabled: face.motion > 0; NumberAnimation { duration: H.fillDuration(face.motion); easing.type: Easing.OutCubic } }
        Image {
            id: strip
            width: face.row.width
            height: 1
            source: face.primary && face.found ? "file://" + face.files.strip : ""
            asynchronous: false
            cache: false
            smooth: false
        }
    }
    // No picture: the same, drawn.
    Loader {
        active: face.decided && !face.shown
        anchors.fill: parent
        sourceComponent: CoverScene {
            motion: face.motion
            progress: face.progress
            bird: face.primary
            tint: face.tint
            mark: face.mark
            giltMark: face.giltMark
        }
    }
}
