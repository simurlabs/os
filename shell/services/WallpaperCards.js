.pragma library

// The wallpaper changer's cards (ADR 0405), as plain functions, so the
// shell and tests/wallpaper_changer_test.sh run the same code. Two groups
// that never mix: the theme in use's own pictures first, in its order,
// then one's own (~/Pictures/Wallpapers, then ~/Pictures). A picture is
// in one group only, and once.

// Every card: { path, name, group, from: "theme" | "own" }.
function cards(themePictures, ownPictures, themeName) {
    const out = [];
    const seen = {};
    const add = (path, from, group) => {
        if (!path || seen[path])
            return;
        seen[path] = true;
        out.push({
            path: path,
            name: nameOf(path),
            group: group,
            from: from
        });
    };
    for (const p of themePictures || [])
        add(p, "theme", themeName);
    for (const p of ownPictures || [])
        add(p, "own", "Yours");
    return out;
}

// A picture's file name, ending and folders taken off.
function fileOf(path) {
    return path.slice(path.lastIndexOf("/") + 1);
}

// A card's name from its file: no ordering number (1-moss.jpg), no
// ending, dashes and underscores as spaces, the first letter capital.
function nameOf(path) {
    const file = fileOf(path);
    const dot = file.lastIndexOf(".");
    const stem = (dot > 0 ? file.slice(0, dot) : file).replace(/^\d+-/, "");
    const spaced = stem.replace(/[-_]+/g, " ").trim() || file;
    return spaced.charAt(0).toUpperCase() + spaced.slice(1);
}

// What the chosen card says under it: its name and its group.
function title(card) {
    return card.name + " · " + card.group;
}

// What letters typed find a card by.
function words(card) {
    return [card.name, card.group, fileOf(card.path)];
}

// What Enter keeps as the Appearance wallpaper: the theme's own picture
// is kept as none (it follows the theme from then on); any other picture
// is pinned by its path.
function keptValue(path, themeWallpaper) {
    return path === themeWallpaper ? "" : path;
}

// Whether the picture being tried (`tried`, a path; "" when none) has no
// card any more: its theme folder went or was renamed, or the file left
// one's Pictures. The room then puts the picture in use back, as the
// Themes room does for a theme that went.
function lost(list, tried) {
    return tried !== "" && !list.some(c => c.path === tried);
}
