/*
 * Caps Lock for Plymouth's X11 renderer, in tests only (ADR 0091,
 * tests/boot_caps.py).
 *
 * The boot screen asks Plymouth.GetCapslockState(), which the script plugin
 * answers with ply_keyboard_get_capslock_state() (plymouth
 * src/plugins/splash/script/script-lib-plymouth.c): the DRM and
 * frame-buffer renderers read the keyboard's own Caps Lock, the X11
 * renderer has no such call and always says off. Preloaded into plymouthd,
 * this answers in its place from the X server's Caps Lock (XKB's locked
 * modifiers, which the Caps Lock key turns), and appends a line to
 * $CAPS_X11_LOG at each ask, so a test can count them. Nothing else of
 * Plymouth is changed.
 *
 *   cc -shared -fPIC -o caps_x11.so caps_x11.c -lX11
 */
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <X11/XKBlib.h>

bool
ply_keyboard_get_capslock_state (void *keyboard)
{
        static Display *display;
        XkbStateRec state;
        const char *log = getenv ("CAPS_X11_LOG");

        (void) keyboard;
        if (log != NULL) {
                FILE *f = fopen (log, "a");
                if (f != NULL) {
                        fputs ("ask\n", f);
                        fclose (f);
                }
        }
        if (display == NULL)
                display = XOpenDisplay (NULL);
        if (display == NULL || XkbGetState (display, XkbUseCoreKbd, &state) != Success)
                return false;
        return (state.locked_mods & LockMask) != 0;
}
