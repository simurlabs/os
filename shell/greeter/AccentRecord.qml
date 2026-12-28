import QtQuick
import Quickshell
import Quickshell.Io
import "Zafaran.js" as Z

// ADR 0358: the theme's accent on the login screen. Root writes one tiny
// record of the last person's accent (`simurvan theme apply` through the
// pkexec helper greeter-accent, crates/simurvan-theme/src/greeter_accent.rs);
// it is read here once, before the first frame (blocking: one line of
// about 50 bytes), never again and never watched, by no process, and
// nothing of anyone's home is read. No record, or one not exactly in its
// form: saffron and gilt, untinted, exactly as before.
//
// The Simurgh stays a vector: its two SVGs, read only when tinted, get
// their one fill set to the accent and its light (Z.recolour, data: URLs
// of SVG that Simurgh.qml draws at the screen's own pixels). Should either
// not take it, everything stays untinted.
//
// The login screen (Greeter.qml) and the desktop's drawn cover
// (HandoffCover.qml, the frame the login screen left) read it the same way.
Scope {
    id: record

    FileView {
        id: accentFile
        path: "/var/lib/simurvan/greeter-accent/accent.json"
        blockLoading: true
        printErrors: false
    }
    readonly property var asked: Z.tint(accentFile.text())

    // The desktop's cover only (never the login screen): at logout the
    // record is read again, so the cover drawn then wears the tint the next
    // login screen will; `moved` says it is not the one read at start.
    function reload() {
        accentFile.reload();
    }
    property string first: ""
    Component.onCompleted: first = marks.tint.accent
    readonly property bool moved: first !== "" && marks.tint.accent !== first

    FileView {
        id: birdSvg
        path: record.asked.tinted ? Quickshell.shellPath("greeter/art/simurgh.svg") : ""
        blockLoading: true
        printErrors: false
    }
    FileView {
        id: giltSvg
        path: record.asked.tinted ? Quickshell.shellPath("greeter/art/gilt.svg") : ""
        blockLoading: true
        printErrors: false
    }

    // { tint: Z.tint(...), bird: the Simurgh's source, gilt: its light's }.
    readonly property var marks: {
        const plain = { tint: Z.tint(""), bird: "art/simurgh.svg", gilt: "art/gilt.svg" };
        const t = record.asked;
        if (!t.tinted)
            return plain;
        const b = Z.recolour(birdSvg.text(), Z.saffron, t.accent);
        const g = Z.recolour(giltSvg.text(), Z.gilt, t.light);
        return b !== "" && g !== "" ? { tint: t, bird: b, gilt: g } : plain;
    }
}
