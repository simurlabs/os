# The Install page's marks: sources and licences (ADR 0365)

Every row of the menu's Install page shows its app's mark in one colour (the theme's text colour). Each file here is one plain `<path>`; `tools/marks.py` turns them into `shell/components/Marks.js`, which `shell/components/Mark.qml` draws. A mark identifies the software it names and implies no endorsement by its owner; the trademarks belong to their owners.

## Simple Icons (`simple-icons/`)

From simple-icons 16.42.0 (npm `simple-icons-16.42.0.tgz`, SHA-256 `8f67a6ef3e7917bdc9cc72e8552eec07ffb5aeb3403e54e27134d17167301171`), licensed CC0-1.0 (https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md). Most marks carry no licence of their own; those that do (ADR 0373) are listed apart below, each with its licence and owner. OpenAI's mark is not in this version, so Codex takes a drawn glyph (ADR 0366). Files are as published, unchanged.

| file | mark of | Simple Icons' source for it |
|---|---|---|
| `simple-icons/audacity.svg` | Audacity | https://github.com/audacity/audacity/blob/c818449c69193f5311b430fbf600d8d6cbe49047/images/audacity.svg |
| `simple-icons/blender.svg` | Blender | https://www.blender.org/about/logo |
| `simple-icons/claude.svg` | Claude | https://claude.ai |
| `simple-icons/claudecode.svg` | Claude Code | https://code.claude.com |
| `simple-icons/cplusplus.svg` | C++ | https://github.com/isocpp/logos/tree/64ef037049f87ac74875dbe72695e59118b52186 |
| `simple-icons/cursor.svg` | Cursor | https://cursor.com/brand |
| `simple-icons/dbeaver.svg` | DBeaver | https://dbeaver.com |
| `simple-icons/discord.svg` | Discord | https://discord.com/branding |
| `simple-icons/docker.svg` | Docker | https://www.docker.com/company/newsroom/media-resources/ |
| `simple-icons/dolphin.svg` | Dolphin | https://github.com/dolphin-emu/dolphin/blob/6851ed73f41f43b9a2da23e7f4cb58f58a904fe2/Data/dolphin-emu.svg |
| `simple-icons/dotnet.svg` | .NET | https://github.com/dotnet/brand/blob/c7d0f51b8ec59531332d05fb27a5b758a7a3d689/logo/dotnet-logo.svg |
| `simple-icons/elixir.svg` | Elixir | https://github.com/elixir-lang/elixir-lang.github.com/tree/031746384ee23b9be19298c92a9699c56cc05845/images/logo |
| `simple-icons/firefox.svg` | Firefox | https://mozilla.design/firefox/logos-usage/ |
| `simple-icons/go.svg` | Go | https://blog.golang.org/go-brand |
| `simple-icons/googlegemini.svg` | Google Gemini | https://gemini.google.com |
| `simple-icons/heroicgameslauncher.svg` | Heroic Games Launcher | https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/blob/aefe212367acbce1964491c8e254826b124e34cb/src/frontend/assets/heroic-icon.svg |
| `simple-icons/kdenlive.svg` | Kdenlive | https://kdenlive.org/trademark-logo/ |
| `simple-icons/kotlin.svg` | Kotlin | https://www.jetbrains.com/company/brand/logos/ |
| `simple-icons/krita.svg` | Krita | https://krita.org/en/about/press/ |
| `simple-icons/libreoffice.svg` | LibreOffice | https://wiki.documentfoundation.org/Marketing/Branding |
| `simple-icons/lmstudio.svg` | LM Studio | https://files.lmstudio.ai/lmstudio_icon2.svg |
| `simple-icons/lua.svg` | Lua | https://www.lua.org/images/ |
| `simple-icons/lutris.svg` | Lutris | https://github.com/lutris/lutris/blob/f62feaef063868cb39afddefbb9ba7a5928bd978/share/icons/hicolor/scalable/apps/lutris.svg |
| `simple-icons/mariadb.svg` | MariaDB | https://mariadb.com/about-us/logos/ |
| `simple-icons/nodedotjs.svg` | Node.js | https://nodejs.org/en/about/branding |
| `simple-icons/obsidian.svg` | Obsidian | https://obsidian.md |
| `simple-icons/obsstudio.svg` | OBS Studio | https://commons.wikimedia.org/wiki/File:OBS.svg |
| `simple-icons/ollama.svg` | Ollama | https://github.com/ollama/ollama/issues/2152#issuecomment-1905286922 |
| `simple-icons/opencode.svg` | OpenCode | https://github.com/anomalyco/opencode/blob/1251a870cb384543c150c4a72fb101b55eec971b/packages/identity/mark.svg |
| `simple-icons/postgresql.svg` | PostgreSQL | https://wiki.postgresql.org/wiki/Logo |
| `simple-icons/qwen.svg` | QWen | https://qwen.ai |
| `simple-icons/retroarch.svg` | RetroArch | https://github.com/libretro/RetroArch/blob/b01aabf7d1f025999ad0f7812e6e6816d011e631/media/retroarch.svg |
| `simple-icons/signal.svg` | Signal | https://signal.org/brand |
| `simple-icons/steam.svg` | Steam | https://partner.steamgames.com/doc/marketing/branding |
| `simple-icons/telegram.svg` | Telegram | https://telegram.org/tour/screenshots |
| `simple-icons/torbrowser.svg` | Tor Browser | https://styleguide.torproject.org/brand-assets |
| `simple-icons/wine.svg` | Wine | https://gitlab.winehq.org/wine/wine/-/blob/658df7f2121d4dc7c6e6044b9527e07391843250/programs/winecfg/logo.svg |
| `simple-icons/zedindustries.svg` | Zed Industries | https://github.com/zed-industries/zed/blob/ccc939124fa2f366b3029926447fd0a0c46a85c7/assets/icons/logo_96.svg |

## Simple Icons marks under their own licences (`simple-icons/`, ADR 0373)

From the same simple-icons 16.42.0 release; Simple Icons records a licence for each of these logos, and each file is redistributed under that licence. Each is © its owner, as published at the source named; Simple Icons drew it as one single-colour path, and `shell/components/Marks.js` carries that path with its numbers respaced and nothing else changed. The trademarks belong to their owners; showing one names the software it stands for and implies no endorsement. The licences: CC BY-SA 4.0 https://creativecommons.org/licenses/by-sa/4.0/legalcode, CC BY-SA 3.0 https://creativecommons.org/licenses/by-sa/3.0/legalcode, CC BY-SA 2.5 https://creativecommons.org/licenses/by-sa/2.5/legalcode, CC BY 4.0 https://creativecommons.org/licenses/by/4.0/legalcode, and MIT as reproduced in full below the table.

| file | mark of | licence (as Simple Icons records it) | Simple Icons' source for it |
|---|---|---|---|
| `simple-icons/gimp.svg` | GIMP | CC-BY-SA-4.0 | https://gitlab.gnome.org/GNOME/gimp-data/-/blob/e62f1905dcef7ec831ea6c052bb035eb37eaa69e/images/logo/gimp-logo-unicolor.svg |
| `simple-icons/githubcopilot.svg` | GitHub Copilot | MIT (GitHub's Primer Octicons) | https://primer.style/foundations/icons/copilot-24 |
| `simple-icons/inkscape.svg` | Inkscape | CC-BY-SA-3.0 | https://inkscape.org/gallery/=inkscape-branding/inkscape-brand-assets/ |
| `simple-icons/php.svg` | PHP | CC-BY-SA-4.0 | https://php.net/download-logos.php |
| `simple-icons/ruby.svg` | Ruby | CC-BY-SA-2.5 | https://www.ruby-lang.org/en/about/logo/ |
| `simple-icons/rust.svg` | Rust | CC-BY-SA-4.0 | https://www.rust-lang.org |
| `simple-icons/vivaldi.svg` | Vivaldi | CC-BY-4.0 | https://vivaldi.com/press |
| `simple-icons/zig.svg` | Zig | CC-BY-SA-4.0 | https://github.com/ziglang/logo/blob/6446ba8e37a0651da720d8869e1ce9264fa0c0b9/zig-mark.svg |

GitHub Copilot's mark (`simple-icons/githubcopilot.svg`), from GitHub's Primer Octicons (https://github.com/primer/octicons), is used under this licence:

```
MIT License

Copyright (c) 2026 GitHub Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Java keeps a drawn glyph: Simple Icons' OpenJDK mark (Duke) is BSD-3-Clause, and its copyright notice could not be read from its source, so it is not shipped without it.

## The app's own symbolic icon (`symbolic/`)

| file | from | licence |
|---|---|---|
| `symbolic/epiphany.svg` | GNOME Web's `org.gnome.Epiphany-symbolic.svg`, https://gitlab.gnome.org/GNOME/epiphany/-/blob/3c79fa3759b4a6b1725fd0e77e20bd560ea6c126/data/icons/hicolor/symbolic/apps/org.gnome.Epiphany-symbolic.svg; its fully opaque path only, with the file's transforms applied, colour removed | GPL-3.0-or-later (Epiphany's), the same as this repository's |

## Drawn for Simurvan (`glyph/`)

Glyphs drawn for Simurvan from plain geometry (circles, rectangles, polygons and round-capped lines on a 24-unit grid), nothing traced or copied from an icon set; GPL-3.0-or-later like the rest of this repository. Each stands for an app that has no free mark of its own:

| file | drawn as | used for |
|---|---|---|
| `glyph/brackets.svg` | angle brackets and a slash | Code |
| `glyph/cube.svg` | an isometric cube | Prism Launcher |
| `glyph/cup.svg` | a steaming cup | Java |
| `glyph/display.svg` | a display with a frame inside | Gamescope |
| `glyph/dualscreen.svg` | a two-screen handheld | DeSmuME |
| `glyph/gamepad.svg` | a gamepad | GameMode |
| `glyph/gauge.svg` | a gauge | MangoHud |
| `glyph/handheld.svg` | a wide handheld | PPSSPP |
| `glyph/key.svg` | a key | Valkey |
| `glyph/keyboard.svg` | a keyboard | qutebrowser |
| `glyph/pencil.svg` | a pencil | Xournal++ |
| `glyph/pocket.svg` | an upright handheld | mGBA |
| `glyph/pointer.svg` | a pointer | ScummVM |
| `glyph/prompt.svg` | a prompt and a cursor bar in a rounded frame | Codex |
| `glyph/sliders.svg` | three sliders | GOverlay |

## Letters

PHP and Vivaldi (whose marks carry a licence of their own) and the four fonts show letters in the theme's font: `php`, `V`, `字`, `Aa`, `=>`, `>_`.
