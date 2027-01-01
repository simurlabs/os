import QtQuick
import qs.services

// The desktop's picture (ADR 0231, 0404), changed by a plain crossfade: the
// picture on the screen stays, whole, until the next one is decoded; the
// next one then fades in over it, and the old one is let go. So a theme
// tried on or a wallpaper set never shows the colour under it between two
// pictures, nor a picture that is no longer the one chosen, and every
// picture is decoded at this screen's size.
//
// Two pictures, used in turn: the one in front (shown, or fading in) and
// the one behind (the old one under a fade, or the next one decoding). A
// picture asked for while another is still decoding takes its place; one
// asked for during a fade ends that fade first. No picture (""), or one
// that cannot be read, fades the one shown out to the colour under it.
// With reduced motion, or while nothing here is drawn (the moving
// wallpaper covers it), each change is at once.
Item {
    id: root

    // The picture to show: a path, or "" for the colour under it.
    property string picture: ""
    // False until the desktop may be drawn (Ui.desktopHeld): nothing is
    // decoded or shown before, and the first picture fades in then.
    property bool live: true
    // The first picture fades in slowly, as the cover goes (ADR 0074); a
    // picture changed fades fast.
    readonly property int firstFade: 420
    readonly property int changeFade: 150

    // The picture wholly on the screen now ("" for none), for tests.
    readonly property string showing: front.path !== "" && front.status === Image.Ready && front.opacity === 1 && !fade.running ? front.path : ""

    readonly property string wanted: live ? picture : ""
    onWantedChanged: want()
    onWidthChanged: resized()
    onHeightChanged: resized()
    // Not drawn (covered, or hidden): a fade would never land, so it ends.
    onVisibleChanged: settle()
    Component.onCompleted: want()

    property bool everShown: false
    property Picture front: a
    property Picture back: b

    function sized(img) {
        return img.sourceSize.width === Math.max(1, Math.round(root.width)) && img.sourceSize.height === Math.max(1, Math.round(root.height));
    }
    function load(img, path) {
        img.sourceSize = Qt.size(Math.max(1, Math.round(root.width)), Math.max(1, Math.round(root.height)));
        img.path = path;
    }
    function drop(img) {
        img.path = "";
        img.opacity = 0;
        img.z = 0;
    }
    function fadeFor(ms) {
        return Theme.reducedMotion || !root.visible ? 0 : ms;
    }

    function want() {
        const p = root.wanted;
        // A fade still running ends first.
        root.settle();
        if (p === "") {
            root.drop(root.back);
            root.fadeOut();
            return;
        }
        if (p === root.front.path && root.front.status === Image.Ready && root.sized(root.front)) {
            // Back to the picture shown: the one decoding is not wanted.
            root.drop(root.back);
            return;
        }
        root.load(root.back, p);
        root.arrived(root.back);
    }
    // A new size: the picture shown is decoded again at it, and crossfades.
    function resized() {
        if (root.wanted !== "" && !root.sized(root.front))
            root.want();
    }
    // The picture behind is decoded (or cannot be): it fades in over the
    // one in front, or, unreadable, the one in front fades out.
    function arrived(img) {
        if (img !== root.back || img.path === "" || img.path !== root.wanted)
            return;
        if (img.status === Image.Error) {
            console.warn("simurvan: wallpaper: cannot read", img.path, "- the theme's colour shows");
            root.drop(img);
            root.fadeOut();
            return;
        }
        if (img.status !== Image.Ready || !root.sized(img))
            return;
        const old = root.front;
        root.front = img;
        root.back = old;
        old.z = 0;
        img.z = 1;
        root.fadeTo(img, 1, root.fadeFor(root.everShown ? root.changeFade : root.firstFade));
        root.everShown = true;
    }
    function fadeOut() {
        if (root.front.path !== "")
            root.fadeTo(root.front, 0, root.fadeFor(root.changeFade));
    }
    function fadeTo(img, to, ms) {
        fade.stop();
        if (ms <= 0) {
            img.opacity = to;
            root.settle();
            return;
        }
        fade.target = img;
        fade.from = img.opacity;
        fade.to = to;
        fade.duration = ms;
        fade.start();
    }
    // A fade at its end, or ended early: the picture faded in is whole and
    // the old one under it let go; one faded out is let go. The picture
    // behind while one decodes (never shown) is left to decode.
    function settle() {
        if (fade.running) {
            fade.stop();
            fade.target.opacity = fade.to;
        }
        if (root.front.opacity === 0 && root.front.path !== "")
            root.drop(root.front);
        if (root.front.opacity === 1 && root.back.opacity === 1)
            root.drop(root.back);
    }

    OpacityAnimator {
        id: fade
        easing.type: Easing.OutCubic
        onFinished: root.settle()
    }

    component Picture: Image {
        property string path: ""
        anchors.fill: parent
        source: path !== "" ? "file://" + path : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        // Decoded once at the screen's size, never kept a second time.
        cache: false
        opacity: 0
        visible: path !== "" && status === Image.Ready
        onStatusChanged: root.arrived(this)
    }
    Picture {
        id: a
    }
    Picture {
        id: b
    }
}
