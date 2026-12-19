# fix for screen readers (archiso releng)
if grep -Fqa 'accessibility=' /proc/cmdline &> /dev/null; then
    setopt SINGLE_LINE_ZLE
fi

# The Simurgh shows until the installer's first frame (ADR 0070): the
# installer quits the boot screen itself, right before it draws. Anything
# else on a console (a script= boot, a shell on another console) gets the
# screen now.
if [[ $(tty) != /dev/tty1 ]] || grep -q 'script=' /proc/cmdline; then
    /usr/local/lib/simurvan/boot-screen handover
fi

~/.automated_script.sh

# Simurvan: the installer starts on the first console (ADR 0022), unless a
# script= boot (the end-to-end test) drives this ISO. Leaving it drops to
# this shell; `simurvan-install` starts it again.
if [[ $(tty) == /dev/tty1 ]] && ! grep -q 'script=' /proc/cmdline; then
    simurvan-install
fi
# However the installer ended, the shell has the screen.
/usr/local/lib/simurvan/boot-screen handover

# The boot hides the console's cursor (vt.global_cursor_default=0, ADR
# 0070) so only the Simurgh shows; a shell needs it back.
printf '\e[?25h'

# Logins are silent (~/.hushlogin, ADR 0026): the help is shown here, once
# the installer is left for this shell or on another console.
[[ -r /etc/motd ]] && cat /etc/motd
