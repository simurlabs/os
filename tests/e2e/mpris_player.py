#!/usr/bin/env python3
"""A stand-in media player on the session bus: mpris_player.py LOG

For the ISO E2E's Media panel check (panels-guest.sh, ADR 0228). It owns
org.mpris.MediaPlayer2.simurvan_e2e and answers MPRIS as a player does:
two tracks, play and pause, next and previous, seek and set position, a
volume that can be set. Every call it gets is one line in LOG ("Play",
"PlayPause", "Next", "Seek 10000000", "SetPosition 90000000", "Volume
0.55"), so the test knows what the panel asked for and not only what the
player shows. It starts playing the first track and runs until killed.

GLib's GIO through ctypes, as portal_chooser.py does: an installed system
has GLib (GTK's) and no Python bindings for D-Bus.
"""

import ctypes
import sys
import time

BUS_NAME = b"org.mpris.MediaPlayer2.simurvan_e2e"
PATH = b"/org/mpris/MediaPlayer2"
TRACKS = [
    ("Panels Track One", "Simurvan E2E", 180),
    ("Panels Track Two", "Simurvan E2E", 240),
]
BOOLS = ["CanGoNext", "CanGoPrevious", "CanPlay", "CanPause", "CanSeek", "CanControl"]
XML = (
    "<node>"
    '<interface name="org.mpris.MediaPlayer2">'
    '<method name="Raise"/><method name="Quit"/>'
    '<property name="CanQuit" type="b" access="read"/>'
    '<property name="CanRaise" type="b" access="read"/>'
    '<property name="HasTrackList" type="b" access="read"/>'
    '<property name="Identity" type="s" access="read"/>'
    '<property name="DesktopEntry" type="s" access="read"/>'
    '<property name="SupportedUriSchemes" type="as" access="read"/>'
    '<property name="SupportedMimeTypes" type="as" access="read"/>'
    "</interface>"
    '<interface name="org.mpris.MediaPlayer2.Player">'
    '<method name="Next"/><method name="Previous"/><method name="Pause"/>'
    '<method name="PlayPause"/><method name="Stop"/><method name="Play"/>'
    '<method name="Seek"><arg name="Offset" type="x" direction="in"/></method>'
    '<method name="SetPosition"><arg name="TrackId" type="o" direction="in"/>'
    '<arg name="Position" type="x" direction="in"/></method>'
    '<method name="OpenUri"><arg name="Uri" type="s" direction="in"/></method>'
    '<signal name="Seeked"><arg name="Position" type="x"/></signal>'
    '<property name="PlaybackStatus" type="s" access="read"/>'
    '<property name="LoopStatus" type="s" access="readwrite"/>'
    '<property name="Rate" type="d" access="readwrite"/>'
    '<property name="Shuffle" type="b" access="readwrite"/>'
    '<property name="Metadata" type="a{sv}" access="read"/>'
    '<property name="Volume" type="d" access="readwrite"/>'
    '<property name="Position" type="x" access="read"/>'
    '<property name="MinimumRate" type="d" access="read"/>'
    '<property name="MaximumRate" type="d" access="read"/>'
    + "".join(f'<property name="{b}" type="b" access="read"/>' for b in BOOLS)
    + "</interface></node>"
)


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    log = open(sys.argv[1], "a", encoding="utf-8")  # noqa: SIM115 (open for the whole run)

    def note(line):
        log.write(line + "\n")
        log.flush()

    gio = ctypes.CDLL("libgio-2.0.so.0")
    glib = ctypes.CDLL("libglib-2.0.so.0")
    p, s = ctypes.c_void_p, ctypes.c_char_p
    gio.g_bus_get_sync.restype = p
    gio.g_bus_get_sync.argtypes = [ctypes.c_int, p, ctypes.POINTER(p)]
    glib.g_variant_new_parsed.restype = p
    glib.g_variant_new_parsed.argtypes = [s]
    glib.g_variant_get_child_value.restype = p
    glib.g_variant_get_child_value.argtypes = [p, ctypes.c_size_t]
    glib.g_variant_get_int64.restype = ctypes.c_int64
    glib.g_variant_get_int64.argtypes = [p]
    glib.g_variant_get_double.restype = ctypes.c_double
    glib.g_variant_get_double.argtypes = [p]
    glib.g_variant_get_boolean.restype = ctypes.c_int
    glib.g_variant_get_boolean.argtypes = [p]
    glib.g_variant_get_string.restype = s
    glib.g_variant_get_string.argtypes = [p, p]
    glib.g_main_context_iteration.restype = ctypes.c_int
    glib.g_main_context_iteration.argtypes = [p, ctypes.c_int]
    gio.g_dbus_node_info_new_for_xml.restype = p
    gio.g_dbus_node_info_new_for_xml.argtypes = [s, ctypes.POINTER(p)]
    gio.g_dbus_node_info_lookup_interface.restype = p
    gio.g_dbus_node_info_lookup_interface.argtypes = [p, s]
    gio.g_dbus_method_invocation_return_value.restype = None
    gio.g_dbus_method_invocation_return_value.argtypes = [p, p]
    gio.g_dbus_connection_emit_signal.restype = ctypes.c_int
    gio.g_dbus_connection_emit_signal.argtypes = [p, s, s, s, s, p, ctypes.POINTER(p)]
    gio.g_dbus_connection_call_sync.restype = p
    gio.g_dbus_connection_call_sync.argtypes = [p, s, s, s, s, p, p, ctypes.c_int, ctypes.c_int, p, ctypes.POINTER(p)]

    method_t = ctypes.CFUNCTYPE(None, p, s, s, s, s, p, p, p)
    get_t = ctypes.CFUNCTYPE(p, p, s, s, s, s, p, p)
    set_t = ctypes.CFUNCTYPE(ctypes.c_int, p, s, s, s, s, p, p, p)

    class VTable(ctypes.Structure):
        _fields_ = [("method_call", method_t), ("get_property", get_t), ("set_property", set_t), ("padding", p * 8)]

    gio.g_dbus_connection_register_object.restype = ctypes.c_uint
    gio.g_dbus_connection_register_object.argtypes = [p, s, p, ctypes.POINTER(VTable), p, p, ctypes.POINTER(p)]

    err = p()
    conn = gio.g_bus_get_sync(2, None, ctypes.byref(err))  # G_BUS_TYPE_SESSION
    if not conn:
        print("error: no session bus", file=sys.stderr)
        return 2

    st = {"track": 0, "status": "Playing", "pos": 0, "t": time.monotonic(), "vol": 0.5, "loop": "None", "shuffle": False, "rate": 1.0}

    def length():
        return TRACKS[st["track"]][2] * 1_000_000

    def position():
        pos = st["pos"]
        if st["status"] == "Playing":
            pos += int((time.monotonic() - st["t"]) * 1_000_000)
        return max(0, min(pos, length()))

    def set_pos(us):
        st["pos"] = max(0, min(int(us), length()))
        st["t"] = time.monotonic()

    def metadata():
        title, artist, _ = TRACKS[st["track"]]
        return (
            f"{{'mpris:trackid': <objectpath '/org/simurvan/e2e/track/{st['track'] + 1}'>, "
            f"'mpris:length': <@x {length()}>, 'xesam:title': <'{title}'>, "
            f"'xesam:artist': <['{artist}']>, 'xesam:album': <'Simurvan E2E'>}}"
        )

    def value(name):
        texts = {
            "CanQuit": "false", "CanRaise": "false", "HasTrackList": "false",
            "Identity": "'Simurvan E2E Player'", "DesktopEntry": "''",
            "SupportedUriSchemes": "@as []", "SupportedMimeTypes": "@as []",
            "PlaybackStatus": f"'{st['status']}'", "LoopStatus": f"'{st['loop']}'",
            "Rate": f"@d {st['rate']}", "Shuffle": "true" if st["shuffle"] else "false",
            "Metadata": metadata(), "Volume": f"@d {st['vol']}", "Position": f"@x {position()}",
            "MinimumRate": "@d 1.0", "MaximumRate": "@d 1.0",
        }
        if name in BOOLS:
            return "true"
        return texts.get(name)

    def changed(*names):
        body = ", ".join(f"'{n}': <{value(n)}>" for n in names)
        params = glib.g_variant_new_parsed(f"('org.mpris.MediaPlayer2.Player', {{{body}}}, @as [])".encode())
        gio.g_dbus_connection_emit_signal(conn, None, PATH, b"org.freedesktop.DBus.Properties", b"PropertiesChanged", params, None)

    def seeked():
        params = glib.g_variant_new_parsed(f"(@x {position()},)".encode())
        gio.g_dbus_connection_emit_signal(conn, None, PATH, b"org.mpris.MediaPlayer2.Player", b"Seeked", params, None)

    def play(status):
        set_pos(position())
        st["status"] = status
        changed("PlaybackStatus")

    def track(by):
        st["track"] = (st["track"] + by) % len(TRACKS)
        set_pos(0)
        changed("Metadata")
        seeked()

    def on_method(_c, _sender, _path, _iface, method, params, invocation, _data):
        m = method.decode()
        if m == "Seek":
            off = glib.g_variant_get_int64(glib.g_variant_get_child_value(params, 0))
            note(f"Seek {off}")
            set_pos(position() + off)
            seeked()
        elif m == "SetPosition":
            to = glib.g_variant_get_int64(glib.g_variant_get_child_value(params, 1))
            note(f"SetPosition {to}")
            set_pos(to)
            seeked()
        else:
            note(m)
            if m == "PlayPause":
                play("Paused" if st["status"] == "Playing" else "Playing")
            elif m == "Play":
                play("Playing")
            elif m == "Pause":
                play("Paused")
            elif m == "Stop":
                set_pos(0)
                play("Stopped")
            elif m == "Next":
                track(1)
            elif m == "Previous":
                track(-1)
        gio.g_dbus_method_invocation_return_value(invocation, None)

    def on_get(_c, _sender, _path, _iface, name, _error, _data):
        text = value(name.decode())
        return glib.g_variant_new_parsed(text.encode()) if text is not None else None

    def on_set(_c, _sender, _path, _iface, name, v, _error, _data):
        n = name.decode()
        if n == "Volume":
            st["vol"] = round(max(0.0, min(1.0, glib.g_variant_get_double(v))), 4)
            note(f"Volume {st['vol']}")
        elif n == "LoopStatus":
            st["loop"] = glib.g_variant_get_string(v, None).decode()
            note(f"LoopStatus {st['loop']}")
        elif n == "Shuffle":
            st["shuffle"] = bool(glib.g_variant_get_boolean(v))
            note(f"Shuffle {st['shuffle']}")
        elif n == "Rate":
            return 1
        else:
            return 0
        changed(n)
        return 1

    vtable = VTable(method_t(on_method), get_t(on_get), set_t(on_set))
    node = gio.g_dbus_node_info_new_for_xml(XML.encode(), ctypes.byref(err))
    if not node:
        print("error: the interface description", file=sys.stderr)
        return 2
    for iface in (b"org.mpris.MediaPlayer2", b"org.mpris.MediaPlayer2.Player"):
        info = gio.g_dbus_node_info_lookup_interface(node, iface)
        if not gio.g_dbus_connection_register_object(conn, PATH, info, ctypes.byref(vtable), None, None, ctypes.byref(err)):
            print(f"error: register {iface.decode()}", file=sys.stderr)
            return 2
    reply = gio.g_dbus_connection_call_sync(
        conn, b"org.freedesktop.DBus", b"/org/freedesktop/DBus", b"org.freedesktop.DBus", b"RequestName",
        glib.g_variant_new_parsed(b"('org.mpris.MediaPlayer2.simurvan_e2e', @u 4)"), None, 0, 5000, None, ctypes.byref(err),
    )
    if not reply:
        print("error: RequestName", file=sys.stderr)
        return 2
    note("started")
    while True:
        glib.g_main_context_iteration(None, 1)


if __name__ == "__main__":
    sys.exit(main())
