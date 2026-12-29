-- Simurvan: the windows that float, centred, never larger than 90 % of
-- the screen, and the picture-in-picture window (ADR 0370). One list,
-- read by hypr/layouts.lua, which makes Hyprland's rules from it, and by
-- tests/hypr_layouts_test.sh. Names are matched whole: a class exactly,
-- a title exactly. Add one here, never a second list elsewhere.
return {
    -- App ids (Wayland) or classes (X11) of dialog-only programs.
    classes = {
        "xdg-desktop-portal-gtk",
        "org.freedesktop.impl.portal.desktop.kde",
        "zenity",
        "org.gnome.Zenity",
        "kdialog",
        "polkit-gnome-authentication-agent-1",
        "org.kde.polkit-kde-authentication-agent-1",
        "lxqt-policykit-agent",
        "pinentry-qt",
        "pinentry-gtk",
        "gcr-prompter",
    },
    -- Titles of an app's own small windows: file and colour pickers.
    titles = {
        "Open File",
        "Open Files",
        "Open Folder",
        "Select Folder",
        "Save File",
        "Save As",
        "Save Image",
        "Choose Files",
        "Select a File",
        "File Upload",
        "Pick a Color",
        "Pick a Colour",
        "Select Color",
        "Select Colour",
        "Choose a color",
    },
    -- A video's picture-in-picture window: floats, pinned, in a corner.
    pip = {
        "Picture-in-Picture",
        "Picture in picture",
        "Picture in Picture",
    },
}
