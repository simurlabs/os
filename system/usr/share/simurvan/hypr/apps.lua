-- Simurvan: the apps the keys open (system layer). The terminal, Files,
-- the web browser and the text editor are the ones chosen in Default apps
-- (the menu's Settings; `simurvan defaults`, ADR 0259), the same choice
-- every app follows when it opens a file or a link: one choice, kept in
-- ~/.config/mimeapps.list and ~/.config/xdg-terminals.list. To have a key
-- run something else instead, set it in ~/.config/simurvan/apps.lua, for
-- example:
--   simurvan.apps.browser = "firefox"

simurvan.apps = {
    terminal = "simurvan defaults open terminal",
    launcher = "fuzzel",
    files = "simurvan defaults open files",
    browser = "simurvan defaults open browser",
    editor = "simurvan defaults open editor",
}
