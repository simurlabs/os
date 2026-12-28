import QtQuick
import qs.services
import qs.components
import "../../services/ClipboardLogic.js" as Logic

// What a copy is, as a small tile (ADR 0329): a picture's own thumbnail,
// a colour's swatch, or a glyph for the rest; a key's in the warning tone.
Rectangle {
    id: root
    property var entry: null
    readonly property string kind: root.entry ? root.entry.kind : ""
    readonly property var swatch: root.kind === "color" ? Logic.color(root.entry.text) : null
    width: 30
    height: 30
    radius: Theme.radiusSmall
    clip: true
    color: root.swatch ? root.swatch.css : root.kind === "secret" ? Qt.alpha(Theme.warning, 0.16) : Theme.glassHover
    border.width: root.swatch ? 1 : 0
    border.color: Qt.alpha(Theme.text, 0.12)
    Image {
        visible: root.kind === "image"
        anchors.fill: parent
        source: root.kind === "image" ? "file://" + root.entry.path : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        sourceSize.width: 60
        sourceSize.height: 60
    }
    Icon {
        visible: root.kind !== "image" && !root.swatch
        anchors.centerIn: parent
        size: 16
        name: ({
                link: "globe",
                file: "file-text",
                code: "terminal",
                secret: "lock",
                email: "mail",
                phone: "phone",
                color: "type"
            })[root.kind] || "type"
        color: root.kind === "secret" ? Theme.warning : Theme.subtext
    }
}
