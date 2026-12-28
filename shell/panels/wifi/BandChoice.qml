import QtQuick
import qs.services
import qs.components

// ADR 0331: which band this network is joined on. Above, quietly, the band
// and channel in use now and how strong. Auto lets the card and the router
// choose, as before; 2.4 or 5 GHz keeps this network on that band
// (NetworkManager's 802-11-wireless.band, saved with the network).
// Only the bands both the Wi-Fi card and this network have are choices;
// one band, no control, only the quiet line. NetworkManager cannot keep a
// network on 6 GHz: 6 GHz is said when in use, never offered. Every value
// comes from Net (PortalLogic.js decides); this only draws it.
Column {
    id: root
    // "5 GHz · channel 36 · strong".
    property string reading: ""
    // [{ id, label }]: Auto and the bands offered; empty for no choice.
    property var options: []
    property string current: "auto"
    property string note: ""
    // Why the last choice was refused (Net.bandError); "" when it was not.
    property string error: ""
    signal chosen(string id)
    spacing: 8

    Item {
        width: parent.width
        height: title.implicitHeight
        Label {
            id: title
            anchors.left: parent.left
            text: "Band"
            small: true
            color: Theme.muted
        }
        Label {
            anchors.right: parent.right
            anchors.left: title.right
            anchors.leftMargin: 12
            horizontalAlignment: Text.AlignRight
            text: root.reading
            small: true
            font.features: {
                "tnum": 1
            }
            color: Theme.subtext
        }
    }
    Segmented {
        width: parent.width
        implicitHeight: 34
        visible: root.options.length > 0
        label: "Band"
        options: root.options
        current: root.current
        onChosen: id => root.chosen(id)
    }
    Label {
        width: parent.width
        visible: root.options.length > 0 || root.error !== ""
        text: root.error !== "" ? root.error : root.note
        small: true
        wrapMode: Text.Wrap
        elide: Text.ElideNone
        color: root.error !== "" ? Theme.danger : Theme.muted
    }
}
