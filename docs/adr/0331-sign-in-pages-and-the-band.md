# 0331. Sign-in pages, and the band a network is on

- Status: proposed (2026-12-26)
- Date: 2026-12-26

## Context

Hotels, airports, trains and cafés often put a sign-in page in front of
the internet: the network joins, but every request is answered by the
network's own page (a room number, a name, an "Accept") until it is
filled in. Today the Wi-Fi panel says the network is joined and its
readings look broken (no delay, no speed), and the only way to the page is
to guess: open a browser and type some plain http address. Browsers that
do find the page keep it: cookies, history and form data from a hotel's
page in the person's own profile.

NetworkManager already knows. Its connectivity check asks one fixed
address every few minutes whether the internet answers; when someone else
answers, its connectivity state is "portal". Quickshell reads that state
live (`Networking.connectivity`) and NetworkManager's switch for the check
(`Networking.connectivityCheckEnabled`), and NetworkManager publishes the
check address on D-Bus (`ConnectivityCheckUri`).

Separately, a network seen on more than one band (2.4 and 5 GHz, now 6)
is joined on whichever the card and the router agree on. That is right
when moving around, but some people want one band kept: a desk next to
the router on 5 GHz, a far room on 2.4. NetworkManager keeps that with
the connection (`802-11-wireless.band`: `a` for 5 GHz, `bg` for 2.4 GHz).
It has no value for 6 GHz.

The proposal (alpha 3, item 8.4) was approved by Saman on 2026-12-26 from
its renders.

## Decision

**1. One source of truth, decisions as pure code.** `shell/services/
Portal.qml` is the one place the shell keeps what it knows of sign-in
pages. It feeds events to `shell/services/PortalLogic.js` and keeps the
model it returns:

- events: `network` (the Wi-Fi network in use changed), `connectivity`
  (NetworkManager's word: unknown, none, portal, limited, full), `probed`
  (the answer of `simurvan net portal`), `open` (Sign in), `exited` (the
  sheet's exit code), `check` (the person's switch), `checkSaid`
  (NetworkManager's own word for the switch), `seen` ("Signed in" was
  shown);
- effects: `probe`, `notify`, `launch`, `close`, `recheck`, `failed`,
  `setCheck`.

`step(model, event)` never changes the model it is given and never
touches the shell; it is tested under node (`tests/shell_portal_test.sh`).
The panel, the network's row, the card and the switch only bind to
Portal's properties (`needsSignIn`, `place`, `secure`, `checking`,
`signedIn`) and call `open()`, `setChecking()` and `seen()`.

Its rules: a sign-in is needed when the check is on, a network is in use
and the word is "portal". The page's address is asked for once
(`simurvan net portal`), and asked again when an answer comes back for a
network no longer in use. **One notice per join, keyed by the
connection's UUID**: "<network> needs you to sign in", with a Sign in
button (`notify-send --wait --action`); the word flapping between portal
and limited on the same join says nothing more. Leaving and joining again
is a new join. Sign in opens one sheet; asked before the address is known,
it opens once it is. The sheet closes itself when the word becomes
"full" (then "Signed in" is said once where the eye is, now if the panel
is open, else when it next opens) or "none", or when the network changes.
Done (exit 0) asks NetworkManager again at once; Cancel or Esc (exit 1)
does nothing more; anything else says the page did not open. A Sign in
asked while the address cannot be learned (the probe gives no answer) says
the same at once, rather than waiting for an answer that will not come.

The shell touches Portal when it starts (shell.qml), as it does the
other services that must watch from the start: a QML singleton is made
on first use, and the panel that uses it may never have opened when a
network asking for a sign-in is joined.

**2. The page in a private web view of its own process.** The sheet is a
separate small program, `shell/signin/SignIn.qml`, run with Qt's `qml6`
runtime. Its interface is narrow and written at the top of the file:

    qml6 SignIn.qml -- URL NETWORK LOOK

URL is NetworkManager's check address, loaded over plain http so the
network's redirects lead to its own page, and the address shown in the
header is where the page really is now, "· not encrypted" when it is
http. NETWORK names it ("Sign in to Hotel-Guest"); LOOK is the shell's
theme as JSON (colours, font, text scale, radii) so the sheet wears the
shell's look. Out comes an exit code: 0 Done, 1 Cancel, Esc or the window
closed, 2 called wrongly, 3 the web engine is not installed. The shell
ends it with SIGTERM when the internet answers or the network goes.

The page itself (`SignInPage.qml`) is a `WebEngineView` with an
off-the-record `WebEngineProfile`, its HTTP cache in memory and no
persistent cookies: nothing from the page outlives the process. Links that
ask for a new window open in the same view, and downloads are not taken.
It is created at run time, so a system without the web engine is told
apart (exit 3) instead of failing silently. A link or a form that asks
for a new window opens in the same view as the request it is
(`request.openIn(view)`): a form posted to `target="_blank"` keeps its
body, which a fresh load of its address would drop. Before the sheet's
window comes, the panel closes: it is a layer above windows that holds
the keyboard, and one surface at a time is the shell's rule. The footer says it: "Nothing
from this page is kept".

The sheet's root is the window itself: the qml runtime wraps a root
Item in a window of its own, which would be a second, empty window. The
window has its own id (`org.simurvan.signin.` and the runtime's name, `qml6` on the system, from
`Qt.application.domain`), and Hyprland's rule (hypr/rules.lua,
`simurvan-sign-in`) floats it centred and pinned, dims the rest
(`dim_around`) and keeps the focus on it (`stay_focused`), so a click
outside does nothing to a half-filled page. qt6-webengine is installed
with the base (BASE_TOOLS, until the aarch64 lock carries it); `qml6`
comes with qt6-declarative, which Quickshell needs.

**3. `simurvan net portal`.** It reads NetworkManager's check address
(busctl, `ConnectivityCheckUri`), follows a plain request to it with curl
(five redirects at most, http and https only) to learn where it lands, and
reads the connection in use (the Wi-Fi device's first). The panel's card
shows that landed address before the sheet opens. With no check address it
fails rather than guess one.

**4. The check is on by default, at the network package's own address.**
`/usr/lib/NetworkManager/conf.d/50-simurvan-connectivity.conf` sets
`[connectivity] enabled=true` and `interval=300`, and writes **no** `uri`:
the address stays the one the network package ships in the same
directory, so Simurvan neither runs nor names an endpoint of its own. The
Wi-Fi panel's Details ends with the switch "Check for sign-in pages" and
the line "The system asks one fixed address every few minutes." (Saman,
2026-12-26: on by default, with that off switch). It writes
NetworkManager's own `ConnectivityCheckEnabled`, which NetworkManager
keeps across restarts; a change made elsewhere is followed, not written
back. Off, no address is asked and no sign-in page is noticed.

**5. The panel.** While a sign-in is needed, the verdict says "Not online
yet" in the accent, the readings and the tools wait, and one card stands
in their place: "Sign in to use the internet", the page's host, and an
accent Sign in button. The panel opens with the focus on the card, so
Enter signs in. The network's row says "Sign in" in the accent where its
check stands; clicking it opens the sheet.

**6. The band.** Details opens on "Band", with the band in use, its
channel and how strong it is on the right ("5 GHz · channel 36 · strong").
Under it is the existing Segmented control: Auto and each band both the
card (`WIFI-PROPERTIES.2GHZ/5GHZ`) and the network (every access point
under its name) have. With one band there is no control, only the line.
Its note says what the choice means: "Joins the best band as you move." or
"Stays on 5 GHz, even where another band is stronger." `simurvan net band
auto|2.4|5` writes `802-11-wireless.band` (empty, `bg`, `a`) to the
connection and joins it again. **6 GHz is never offered**: NetworkManager
has no value that keeps a network on it, and writing `a` would keep it on
5 GHz instead. It is shown as the band in use when it is. A band the
network is kept on stays a choice even when it is out of reach, so the pin
can always be undone. A pin never strands a network: when the person joins a
saved network kept on a band it cannot be joined on here (only its
2.4 GHz radio heard), the join clears the pin and joins on any band, and
the panel then reads Auto; `simurvan net band auto --network NAME` undoes a
pin out of reach too. The pin is cleared only when that join
succeeds; otherwise it is put back and the first error is said. A band
NetworkManager refuses is said under the control, in the danger colour,
until the next choice or another network; an answer that comes back
after another network is in use is not said under it. The old Band and Channel cells of Details become one
Rate cell. Which bands are offered and what is written are pure functions
in PortalLogic.js and net.rs, both tested.

## Alternatives rejected

- **The web view inside the shell.** Quickshell 0.3.2 does not start Qt
  WebEngine (it must be set up before the application object), and a page
  of the network's choosing inside the process that draws the whole
  desktop is the wrong place for it: a crash or a hang would take the bar
  and the lock with it.
- **The person's browser.** It is the obvious way and the one that keeps
  the most: cookies, history and form data from the network's page in the
  person's own profile, and one more tab to close. It also takes away the
  automatic close when the internet answers.
- **A fresh temporary browser profile.** The fallback the brief allowed if
  no web view could be shipped. Qt WebEngine can be: it is one package,
  and qml6 is already installed with Quickshell. So the fallback was not
  needed; without the engine the sheet says the page did not open.
- **A dedicated compiled program for the sheet.** It would be cleaner
  than a QML file run by qml6 but would add a C++ build to packaging for
  about two hundred lines of QML. The qml6 runtime sets the OpenGL context
  sharing the web engine needs.
- **The sheet's frame drawn by the shell around a separate web view.**
  Wayland does not let one client place or embed another's window, and a
  layer above windows would cover the page. The whole sheet is one window,
  and the dimming is the compositor's (`dim_around`).
- **Our own check address.** It would mean running and naming an endpoint
  every Simurvan machine asks every few minutes. The package's own default
  is already there.
- **A 6 GHz pin through the BSSID or the channel.** Pinning one access
  point breaks roaming, and NetworkManager does not take a 6 GHz channel
  without a band; neither is the band pin it looks like.

## Consequences

- A network that asks for a sign-in is said once, in the panel and in one
  notice, and its page opens in a sheet that keeps nothing and closes
  itself once the internet answers.
- qt6-webengine is installed (one of the larger Qt packages), used only while the
  sheet is open.
- The sheet's window rule is Hyprland's. Under another compositor the
  window opens as a normal window, undimmed.
- A wired network with a sign-in page is noticed by NetworkManager too,
  but the panel that offers Sign in is Wi-Fi's.
- A page that sends the person on with JavaScript rather than a redirect
  shows the check address until it does.
- Not checked on real hardware: a real captive portal network, the band
  pin on real adapters, and the sheet under Hyprland. The sheet, its web
  view and a redirecting local portal were run in a headless compositor.
