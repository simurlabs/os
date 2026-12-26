import QtQuick
import QtWebEngine

// The network's own page, in a private web view (ADR 0331): an
// off-the-record profile keeps its cookies, its cache and everything
// typed in memory only, gone with this process. Created by SignIn.qml at
// run time, so a system without the web engine is told apart (exit 3).
Item {
    id: root
    property url start
    // Where the page really is now, redirects and links followed.
    property string current: String(root.start)
    property bool loading: view.loading
    // How tall the page is, once loaded: the sheet takes that height, up
    // to what the screen allows, and a longer page scrolls.
    property real contentHeight: 0

    WebEngineProfile {
        id: privateProfile
        offTheRecord: true
        httpCacheType: WebEngineProfile.MemoryHttpCache
        persistentCookiesPolicy: WebEngineProfile.NoPersistentCookies
    }

    WebEngineView {
        id: view
        anchors.fill: parent
        focus: true
        profile: privateProfile
        url: root.start
        onUrlChanged: root.current = String(url)
        // A link or a form that asks for a new window opens here, as the
        // request it is: a form posted to target="_blank" keeps its body
        // (a fresh load of its address would lose the answers given).
        onNewWindowRequested: request => request.openIn(view)
        onLoadingChanged: info => {
            if (info.status === WebEngineView.LoadSucceededStatus)
                view.runJavaScript("document.documentElement.scrollHeight", h => root.contentHeight = Number(h) || 0);
        }
    }

    function focusPage() {
        view.forceActiveFocus();
    }
}
