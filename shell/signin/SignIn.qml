import QtQuick
import QtQuick.Shapes
import QtQuick.Window
import "../components/Icons.js" as Icons

// The sign-in sheet (ADR 0331): a network's own sign-in page, in a
// separate small process the shell starts, never in the person's browser
// and never inside the shell.
//
//   qml6 SignIn.qml -- URL NETWORK LOOK
//
//   URL      NetworkManager's check address; loaded over plain http, the
//            network's redirects followed, so the page shown is the one
//            the network sends and its address is said as it is
//   NETWORK  the network's name, for the title
//   LOOK     the shell's theme as JSON (Portal.look()): colours, font,
//            text scale, radii
//
//   exit 0   Done: the shell asks NetworkManager again at once
//   exit 1   Cancel, Esc, or the window closed
//   exit 2   called wrongly
//   exit 3   the web engine is not installed
//   SIGTERM  from the shell: the internet answered, or the network went
//
// Nothing is kept: the page runs in an off-the-record profile
// (SignInPage.qml) that lives in this process's memory only. The window
// is found by its own id (org.simurvan.signin.qml): the compositor floats
// it centred, dims the rest and keeps the focus on it (hypr/rules.lua).
Item {
    id: root

    readonly property var args: {
        const a = Qt.application.arguments;
        const i = a.indexOf("--");
        return i >= 0 ? a.slice(i + 1) : [];
    }
    readonly property string start: args.length >= 1 ? args[0] : ""
    readonly property string ssid: args.length >= 2 ? args[1] : ""
    readonly property var look: {
        try {
            return JSON.parse(args.length >= 3 ? args[2] : "{}") || {};
        } catch (e) {
            return {};
        }
    }
    readonly property bool dark: look.dark === true
    readonly property color surface: look.surface || "transparent"
    readonly property color raised: look.raised || "transparent"
    readonly property color text: look.text || "transparent"
    readonly property color subtext: look.subtext || "transparent"
    readonly property color muted: look.muted || "transparent"
    readonly property color accent: look.accent || "transparent"
    readonly property color accentInk: look.accentInk || "transparent"
    readonly property color border: look.border || "transparent"
    readonly property string font: look.font || ""
    readonly property real textScale: look.textScale || 1
    readonly property int radius: look.radius || 0
    readonly property int radiusSmall: look.radiusSmall || 0

    // The page as people read it: no scheme, query or fragment.
    function place(url) {
        return String(url).replace(/^[a-z]+:\/\//i, "").replace(/[?#].*$/, "").replace(/\/+$/, "");
    }

    property Item page: null
    readonly property string current: page ? page.current : start

    Component.onCompleted: {
        if (!/^https?:\/\//.test(root.start) || root.ssid === "" || !root.look.surface || !root.look.text || !root.look.accent) {
            Qt.exit(2);
            return;
        }
        // The window's id for the compositor's rule: the reversed domain
        // and the program's name, org.simurvan.signin.qml.
        Qt.application.domain = "signin.simurvan.org";
        const c = Qt.createComponent("SignInPage.qml", Component.PreferSynchronous);
        if (c.status !== Component.Ready) {
            console.warn(c.errorString());
            Qt.exit(3);
            return;
        }
        root.page = c.createObject(holder, {
            start: root.start
        });
        root.page.anchors.fill = holder;
        win.visible = true;
        root.page.focusPage();
    }

    component Glyph: Item {
        id: g
        property string name: ""
        property color color: root.muted
        property real size: 16
        width: size
        height: size
        Shape {
            width: 24
            height: 24
            scale: g.size / 24
            transformOrigin: Item.TopLeft
            preferredRendererType: Shape.GeometryRenderer
            ShapePath {
                strokeColor: g.color
                strokeWidth: 1.75
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                PathSvg {
                    path: Icons.path(g.name)
                }
            }
        }
    }

    component Words: Text {
        property bool small: false
        property bool strong: false
        font.family: root.font
        font.pixelSize: Math.round((small ? 12 : 14) * root.textScale)
        font.weight: strong ? Font.DemiBold : Font.Normal
        color: root.text
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
    }

    component Press: Rectangle {
        id: b
        property string label: ""
        property bool primary: false
        signal clicked
        implicitWidth: word.implicitWidth + 28
        implicitHeight: 34
        radius: root.radiusSmall
        color: primary ? root.accent : (hover.containsMouse ? Qt.tint(root.raised, Qt.alpha(root.text, 0.07)) : root.raised)
        border.width: activeFocus ? 2 : 0
        border.color: Qt.alpha(root.accent, 0.55)
        activeFocusOnTab: true
        Accessible.role: Accessible.Button
        Accessible.name: label
        Keys.onReturnPressed: b.clicked()
        Keys.onEnterPressed: b.clicked()
        Keys.onSpacePressed: b.clicked()
        Words {
            id: word
            anchors.centerIn: parent
            text: b.label
            strong: b.primary
            color: b.primary ? root.accentInk : root.text
        }
        MouseArea {
            id: hover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: b.clicked()
        }
    }

    Window {
        id: win
        visible: false
        title: "Sign in to " + root.ssid
        flags: Qt.FramelessWindowHint
        color: "transparent"
        width: 560
        // As tall as the page, between a short page and what the screen
        // allows; before it has loaded, a usual sign-in page's height.
        readonly property real most: Math.max(320, (Screen.desktopAvailableHeight || 900) - 160)
        readonly property real pageHeight: root.page && root.page.contentHeight > 0 ? root.page.contentHeight : 460
        height: Math.round(Math.min(most, Math.max(240, pageHeight) + head.height + foot.height + 2))
        onClosing: Qt.exit(1)

        Shortcut {
            sequence: "Escape"
            context: Qt.WindowShortcut
            onActivated: Qt.exit(1)
        }

        Rectangle {
            id: card
            anchors.fill: parent
            radius: root.radius
            color: root.surface
            border.width: 1
            border.color: Qt.alpha(root.border, 0.9)
            clip: true

            // Who asks, and where the page really is.
            Item {
                id: head
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 66
                Rectangle {
                    id: mark
                    anchors.left: parent.left
                    anchors.leftMargin: 18
                    anchors.verticalCenter: parent.verticalCenter
                    width: 34
                    height: 34
                    radius: height / 2
                    color: Qt.alpha(root.accent, 0.16)
                    Glyph {
                        anchors.centerIn: parent
                        name: "wifi"
                        size: 17
                        color: root.accent
                    }
                }
                Column {
                    anchors.left: mark.right
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.rightMargin: 18
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    Words {
                        width: parent.width
                        text: "Sign in to " + root.ssid
                        strong: true
                        font.pixelSize: Math.round(15 * root.textScale)
                    }
                    Row {
                        width: parent.width
                        spacing: 6
                        Glyph {
                            anchors.verticalCenter: parent.verticalCenter
                            name: "globe"
                            size: 12
                        }
                        Words {
                            id: addr
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.min(implicitWidth, parent.width - 18 - (plain.visible ? plain.implicitWidth + 6 : 0))
                            text: root.place(root.current)
                            small: true
                            color: root.subtext
                        }
                        // An http page: what is typed there travels in the clear.
                        Words {
                            id: plain
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.current.indexOf("https://") !== 0
                            text: "· not encrypted"
                            small: true
                            color: root.muted
                        }
                    }
                }
            }
            Rectangle {
                id: headLine
                height: 1
                color: Qt.alpha(root.border, 0.9)
                anchors.top: head.bottom
                anchors.left: parent.left
                anchors.right: parent.right
            }

            // The network's own page.
            Item {
                id: holder
                anchors.top: headLine.bottom
                anchors.bottom: footLine.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 1
                anchors.rightMargin: 1
            }

            Rectangle {
                id: footLine
                height: 1
                color: Qt.alpha(root.border, 0.9)
                anchors.bottom: foot.top
                anchors.left: parent.left
                anchors.right: parent.right
            }
            // What is kept (nothing), and the two ways out.
            Item {
                id: foot
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 60
                Row {
                    anchors.left: parent.left
                    anchors.leftMargin: 18
                    anchors.right: buttons.left
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8
                    Glyph {
                        id: keep
                        anchors.verticalCenter: parent.verticalCenter
                        name: "eye-off"
                        size: 14
                    }
                    Words {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - keep.width - 8
                        text: "Nothing from this page is kept"
                        small: true
                        color: root.muted
                    }
                }
                Row {
                    id: buttons
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8
                    Press {
                        label: "Cancel"
                        onClicked: Qt.exit(1)
                    }
                    Press {
                        label: "Done"
                        primary: true
                        onClicked: Qt.exit(0)
                    }
                }
            }
        }
    }
}
