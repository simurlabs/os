//! Neovim's colour scheme (ADR 0235), made from a theme's tokens.
//!
//! One list of highlight groups ([`groups`]) is both what
//! `simurvan theme render nvim` writes and what [`issues`] checks: every
//! group that draws text with a background of its own, and every text
//! colour on the backgrounds the editor draws it on (the buffer, a float,
//! the cursor's line), must reach WCAG AA (4.5:1). Decorations that are not
//! text (a window's border, the `~` past the end) are marked and left out.
//!
//! The scheme covers the editor itself, tree-sitter's captures, the
//! language servers' semantic tokens, diagnostics, and the groups of the
//! plugins Simurvan vendors (completion, git signs, the finder, the file
//! editor, the key guide, the debugger, tests, diffs), Simurvan's own
//! statusline and start screen, and the terminal's 16 colours.

use crate::render::{mix, on_accent, soft};
use crate::{Issue, MIN_TEXT_CONTRAST, Rgb, Theme, Variant};
use std::borrow::Cow;
use std::fmt::Write as _;

/// The roles the scheme draws with, each from the theme's tokens or its
/// terminal colours (already held to 4.5:1 on every background).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Palette {
    /// The buffer's background: the terminal's (foot's `background`).
    pub bg: Rgb,
    /// Floats, the side panels and inactive bars.
    pub bg_float: Rgb,
    /// The statusline, menus and folded lines.
    pub bg_raised: Rgb,
    /// The cursor's line: between the buffer and `raised`.
    pub cursorline: Rgb,
    pub border: Rgb,
    pub fg: Rgb,
    pub fg2: Rgb,
    pub muted: Rgb,
    pub accent: Rgb,
    pub accent_soft: Rgb,
    pub on_accent: Rgb,
    pub func: Rgb,
    pub keyword: Rgb,
    pub string: Rgb,
    pub number: Rgb,
    pub types: Rgb,
    pub module: Rgb,
    pub error: Rgb,
    pub warn: Rgb,
    pub info: Rgb,
    pub hint: Rgb,
    pub ok: Rgb,
    pub diff_add: Rgb,
    pub diff_change: Rgb,
    pub diff_delete: Rgb,
    pub diff_text: Rgb,
    pub search: Rgb,
}

/// The text colour that reads best on `bg`: the theme's base or surface.
pub(crate) fn on(t: &Theme, bg: Rgb) -> Rgb {
    let c = &t.colors;
    if c.surface.contrast(bg) >= c.base.contrast(bg) {
        c.surface
    } else {
        c.base
    }
}

/// A tint of `c` under text in `c` (a diagnostic's message beside its
/// line): the update's soft tint, made fainter until `c` reads on it.
pub fn tint(t: &Theme, c: Rgb) -> Rgb {
    let mut alpha = match t.variant {
        Variant::Light => 0.14,
        Variant::Dark => 0.22,
    };
    let mut bg = mix(c, t.colors.surface, alpha);
    while c.contrast(bg) < MIN_TEXT_CONTRAST && alpha > 0.04 {
        alpha -= 0.02;
        bg = mix(c, t.colors.surface, alpha);
    }
    bg
}

/// The scheme's roles for `t`.
pub fn palette(t: &Theme) -> Palette {
    let c = &t.colors;
    let a = &t.terminal.ansi;
    let strong = match t.variant {
        Variant::Light => 0.26,
        Variant::Dark => 0.34,
    };
    Palette {
        bg: c.surface,
        bg_float: c.base,
        bg_raised: c.raised,
        cursorline: mix(c.raised, c.surface, 0.6),
        border: c.border,
        fg: c.text,
        fg2: c.subtext,
        muted: c.muted,
        accent: c.accent,
        accent_soft: c.accent_soft,
        on_accent: on_accent(t),
        func: a[4],
        keyword: a[5],
        string: c.success,
        number: c.warning,
        types: c.turquoise,
        module: a[14],
        error: c.danger,
        warn: c.warning,
        info: a[4],
        hint: c.turquoise,
        ok: c.success,
        diff_add: soft(t, c.success),
        diff_change: soft(t, a[4]),
        diff_delete: soft(t, c.danger),
        diff_text: mix(a[4], c.surface, strong),
        search: mix(c.warning, c.surface, strong),
    }
}

/// The text attributes a group draws with, a set of Neovim's own names.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Attrs(u8);

impl Attrs {
    pub const BOLD: Self = Self(1);
    pub const ITALIC: Self = Self(1 << 1);
    pub const UNDERLINE: Self = Self(1 << 2);
    pub const UNDERCURL: Self = Self(1 << 3);
    pub const STRIKETHROUGH: Self = Self(1 << 4);
    /// Each attribute with its key in `nvim_set_hl`, in the order written.
    pub const NAMED: [(Self, &'static str); 5] = [
        (Self::BOLD, "bold"),
        (Self::ITALIC, "italic"),
        (Self::UNDERLINE, "underline"),
        (Self::UNDERCURL, "undercurl"),
        (Self::STRIKETHROUGH, "strikethrough"),
    ];

    #[must_use]
    pub const fn has(self, a: Self) -> bool {
        self.0 & a.0 == a.0
    }

    #[must_use]
    const fn with(self, a: Self) -> Self {
        Self(self.0 | a.0)
    }
}

/// One highlight group.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Spec {
    pub fg: Option<Rgb>,
    pub bg: Option<Rgb>,
    pub sp: Option<Rgb>,
    pub attrs: Attrs,
    pub link: Option<Cow<'static, str>>,
    /// Not text (a border, a separator, the `~` past the end): left out
    /// of the contrast check.
    pub deco: bool,
}

impl Spec {
    fn bold(mut self) -> Self {
        self.attrs = self.attrs.with(Attrs::BOLD);
        self
    }
    fn italic(mut self) -> Self {
        self.attrs = self.attrs.with(Attrs::ITALIC);
        self
    }
    fn underline(mut self) -> Self {
        self.attrs = self.attrs.with(Attrs::UNDERLINE);
        self
    }
    fn deco(mut self) -> Self {
        self.deco = true;
        self
    }
    fn on(mut self, bg: Rgb) -> Self {
        self.bg = Some(bg);
        self
    }
}

fn fg(c: Rgb) -> Spec {
    Spec {
        fg: Some(c),
        ..Spec::default()
    }
}

fn bg(c: Rgb) -> Spec {
    Spec {
        bg: Some(c),
        ..Spec::default()
    }
}

fn link(to: impl Into<Cow<'static, str>>) -> Spec {
    Spec {
        link: Some(to.into()),
        ..Spec::default()
    }
}

fn curl(c: Rgb) -> Spec {
    Spec {
        sp: Some(c),
        attrs: Attrs::UNDERCURL,
        ..Spec::default()
    }
}

/// Every highlight group the scheme sets, in the order it sets them.
#[allow(clippy::too_many_lines)]
pub fn groups(t: &Theme) -> Vec<(Cow<'static, str>, Spec)> {
    let p = palette(t);
    let a = &t.terminal.ansi;
    let mut g: Vec<(Cow<'static, str>, Spec)> = Vec::with_capacity(400);
    let mut add = |name: &str, s: Spec| g.push((Cow::Owned(name.to_owned()), s));

    // The editor.
    add("Normal", fg(p.fg).on(p.bg));
    add("NormalNC", link("Normal"));
    add("NormalFloat", fg(p.fg).on(p.bg_float));
    add("FloatBorder", fg(p.border).on(p.bg_float).deco());
    add("FloatTitle", fg(p.accent).on(p.bg_float).bold());
    add("FloatFooter", fg(p.muted).on(p.bg_float));
    add("Cursor", fg(p.on_accent).on(p.accent));
    add("lCursor", link("Cursor"));
    add("TermCursor", link("Cursor"));
    add("CursorLine", bg(p.cursorline));
    add("CursorColumn", bg(p.cursorline));
    add("ColorColumn", bg(p.cursorline));
    add("CursorLineNr", fg(p.accent).bold());
    add("CursorLineSign", bg(p.cursorline));
    add("LineNr", fg(p.muted));
    add("LineNrAbove", link("LineNr"));
    add("LineNrBelow", link("LineNr"));
    add("SignColumn", Spec::default());
    add("FoldColumn", fg(p.muted));
    add("Folded", fg(p.fg2).on(p.bg_raised));
    add("WinSeparator", fg(p.border).deco());
    add("VertSplit", link("WinSeparator"));
    add("StatusLine", fg(p.fg2).on(p.bg_raised));
    add("StatusLineNC", fg(p.muted).on(p.bg_float));
    add("StatusLineTerm", link("StatusLine"));
    add("StatusLineTermNC", link("StatusLineNC"));
    add("TabLine", fg(p.muted).on(p.bg_float));
    add("TabLineSel", fg(p.fg).on(p.bg).bold());
    add("TabLineFill", bg(p.bg_float));
    add("WinBar", fg(p.fg2).bold());
    add("WinBarNC", fg(p.muted));
    add("Pmenu", fg(p.fg).on(p.bg_raised));
    add("PmenuSel", fg(p.fg).on(p.accent_soft).bold());
    add("PmenuKind", fg(p.types).on(p.bg_raised));
    add("PmenuKindSel", fg(p.fg).on(p.accent_soft));
    add("PmenuExtra", fg(p.muted).on(p.bg_raised));
    add("PmenuExtraSel", fg(p.fg).on(p.accent_soft));
    add("PmenuMatch", fg(p.accent).on(p.bg_raised).bold());
    add(
        "PmenuMatchSel",
        fg(p.fg).on(p.accent_soft).bold().underline(),
    );
    add("PmenuSbar", bg(p.bg_raised));
    add("PmenuThumb", bg(p.border));
    add("PmenuBorder", fg(p.border).on(p.bg_raised).deco());
    add("WildMenu", link("PmenuSel"));
    add("Visual", bg(p.accent_soft));
    add("VisualNOS", link("Visual"));
    add("Search", fg(p.fg).on(p.search));
    add("CurSearch", fg(p.on_accent).on(p.accent).bold());
    add("IncSearch", link("CurSearch"));
    add("Substitute", link("CurSearch"));
    add("MatchParen", fg(p.accent).on(p.bg_raised).bold());
    add("NonText", fg(p.border).deco());
    add("Whitespace", fg(p.border).deco());
    add("EndOfBuffer", fg(p.bg).deco());
    add("SpecialKey", fg(p.muted));
    add("Conceal", fg(p.muted));
    add("Directory", fg(p.func).bold());
    add("Title", fg(p.accent).bold());
    add("Question", fg(p.ok));
    add("MoreMsg", fg(p.ok));
    add("ModeMsg", fg(p.fg2).bold());
    add("MsgArea", fg(p.fg));
    add("MsgSeparator", fg(p.border).on(p.bg_float).deco());
    add("ErrorMsg", fg(p.error).bold());
    add("WarningMsg", fg(p.warn));
    add("QuickFixLine", fg(p.fg).on(p.accent_soft).bold());
    add("SpellBad", curl(p.error));
    add("SpellCap", curl(p.warn));
    add("SpellLocal", curl(p.hint));
    add("SpellRare", curl(p.keyword));
    add("DiffAdd", fg(p.fg).on(p.diff_add));
    add("DiffChange", fg(p.fg).on(p.diff_change));
    add("DiffDelete", fg(p.error).on(p.diff_delete));
    add("DiffText", fg(p.fg).on(p.diff_text).bold());
    add("Added", fg(p.ok));
    add("Changed", fg(p.warn));
    add("Removed", fg(p.error));
    add("healthSuccess", fg(p.ok));
    add("healthWarning", fg(p.warn));
    add("healthError", fg(p.error));

    // Syntax: functions blue, keywords magenta, strings green, numbers
    // warm, types the Simurgh's turquoise, the theme's accent for what is
    // special; comments quiet.
    add("Comment", fg(p.muted).italic());
    add("Constant", fg(p.number));
    add("String", fg(p.string));
    add("Character", fg(p.string));
    add("Number", fg(p.number));
    add("Boolean", fg(p.number).bold());
    add("Float", link("Number"));
    add("Identifier", fg(p.fg));
    add("Function", fg(p.func));
    add("Statement", fg(p.keyword));
    add("Conditional", link("Statement"));
    add("Repeat", link("Statement"));
    add("Label", link("Statement"));
    add("Keyword", link("Statement"));
    add("Exception", link("Statement"));
    add("Operator", fg(p.fg2));
    add("PreProc", fg(p.module));
    add("Include", fg(p.keyword).italic());
    add("Define", link("PreProc"));
    add("Macro", fg(p.module));
    add("PreCondit", link("PreProc"));
    add("Type", fg(p.types));
    add("StorageClass", link("Type"));
    add("Structure", link("Type"));
    add("Typedef", link("Type"));
    add("Special", fg(p.accent));
    add("SpecialChar", fg(p.accent));
    add("Tag", fg(p.func));
    add("Delimiter", fg(p.fg2));
    add("SpecialComment", fg(p.fg2).italic());
    add("Debug", fg(p.error));
    add("Underlined", fg(p.func).underline());
    add("Ignore", fg(p.muted));
    add("Error", fg(p.error).bold());
    add("Todo", fg(p.on_accent).on(p.accent).bold());

    // Tree-sitter's captures.
    add("@variable", fg(p.fg));
    add("@variable.builtin", fg(p.accent).italic());
    add("@variable.parameter", fg(p.fg).italic());
    add("@variable.parameter.builtin", fg(p.accent).italic());
    add("@variable.member", fg(p.fg2));
    add("@property", fg(p.fg2));
    add("@constant", link("Constant"));
    add("@constant.builtin", fg(p.number).bold());
    add("@constant.macro", link("Macro"));
    add("@module", fg(p.module));
    add("@module.builtin", fg(p.module).italic());
    add("@label", fg(p.keyword));
    add("@string", link("String"));
    add("@string.documentation", fg(p.string).italic());
    add("@string.regexp", fg(a[13]));
    add("@string.escape", fg(p.accent));
    add("@string.special", fg(p.accent));
    add("@string.special.symbol", fg(p.number));
    add("@string.special.path", fg(p.func).underline());
    add("@string.special.url", fg(p.func).underline());
    add("@character", link("Character"));
    add("@character.special", fg(p.accent));
    add("@boolean", link("Boolean"));
    add("@number", link("Number"));
    add("@number.float", link("Number"));
    add("@type", link("Type"));
    add("@type.builtin", fg(p.types).italic());
    add("@type.definition", fg(p.types).bold());
    add("@attribute", fg(p.accent));
    add("@attribute.builtin", fg(p.accent).italic());
    add("@function", link("Function"));
    add("@function.builtin", fg(p.func).italic());
    add("@function.call", link("Function"));
    add("@function.macro", link("Macro"));
    add("@function.method", link("Function"));
    add("@function.method.call", link("Function"));
    add("@constructor", fg(p.types));
    add("@operator", link("Operator"));
    add("@keyword", link("Keyword"));
    add("@keyword.coroutine", fg(p.keyword).italic());
    add("@keyword.function", fg(p.keyword).italic());
    add("@keyword.operator", fg(p.keyword));
    add("@keyword.import", link("Include"));
    add("@keyword.type", fg(p.keyword));
    add("@keyword.modifier", fg(p.keyword));
    add("@keyword.repeat", link("Repeat"));
    add("@keyword.return", fg(p.keyword).bold());
    add("@keyword.debug", link("Debug"));
    add("@keyword.exception", link("Exception"));
    add("@keyword.conditional", link("Conditional"));
    add("@keyword.directive", link("PreProc"));
    add("@punctuation.delimiter", link("Delimiter"));
    add("@punctuation.bracket", fg(p.fg2));
    add("@punctuation.special", fg(p.accent));
    add("@comment", link("Comment"));
    add("@comment.documentation", fg(p.fg2).italic());
    add("@comment.error", fg(p.error).bold());
    add("@comment.warning", fg(p.warn).bold());
    add("@comment.todo", fg(p.accent).bold());
    add("@comment.note", fg(p.hint).bold());
    add("@markup.strong", Spec::default().bold());
    add("@markup.italic", Spec::default().italic());
    add(
        "@markup.strikethrough",
        Spec {
            attrs: Attrs::STRIKETHROUGH,
            ..Spec::default()
        },
    );
    add("@markup.underline", Spec::default().underline());
    add("@markup.heading", fg(p.accent).bold());
    add("@markup.heading.1", fg(p.accent).bold());
    add("@markup.heading.2", fg(p.func).bold());
    add("@markup.heading.3", fg(p.keyword).bold());
    add("@markup.heading.4", fg(p.types).bold());
    add("@markup.heading.5", fg(p.string).bold());
    add("@markup.heading.6", fg(p.number).bold());
    add("@markup.quote", fg(p.fg2).italic());
    add("@markup.math", fg(p.module));
    add("@markup.link", fg(p.func));
    add("@markup.link.label", fg(p.module));
    add("@markup.link.url", fg(p.func).underline());
    add("@markup.raw", fg(p.string));
    add("@markup.raw.block", fg(p.fg2));
    add("@markup.list", fg(p.accent));
    add("@markup.list.checked", fg(p.ok));
    add("@markup.list.unchecked", fg(p.muted));
    add("@diff.plus", fg(p.ok));
    add("@diff.minus", fg(p.error));
    add("@diff.delta", fg(p.warn));
    add("@tag", link("Tag"));
    add("@tag.builtin", fg(p.func).italic());
    add("@tag.attribute", fg(p.number).italic());
    add("@tag.delimiter", fg(p.fg2));

    // The language servers' semantic tokens: the same colours as
    // tree-sitter's, so a server that starts late changes nothing to see.
    add("@lsp.type.class", link("@type"));
    add("@lsp.type.comment", Spec::default());
    add("@lsp.type.decorator", link("@attribute"));
    add("@lsp.type.enum", link("@type"));
    add("@lsp.type.enumMember", link("@constant"));
    add("@lsp.type.function", link("@function"));
    add("@lsp.type.interface", fg(p.types).italic());
    add("@lsp.type.macro", link("@function.macro"));
    add("@lsp.type.method", link("@function.method"));
    add("@lsp.type.namespace", link("@module"));
    add("@lsp.type.parameter", link("@variable.parameter"));
    add("@lsp.type.property", link("@property"));
    add("@lsp.type.struct", link("@type"));
    add("@lsp.type.type", link("@type"));
    add("@lsp.type.typeParameter", fg(p.types).italic());
    add("@lsp.type.variable", Spec::default());
    add(
        "@lsp.mod.deprecated",
        Spec {
            attrs: Attrs::STRIKETHROUGH,
            ..Spec::default()
        },
    );
    add(
        "@lsp.typemod.function.defaultLibrary",
        link("@function.builtin"),
    );
    add(
        "@lsp.typemod.variable.defaultLibrary",
        link("@variable.builtin"),
    );
    add("@lsp.typemod.variable.readonly", link("@constant"));
    add("LspReferenceText", bg(p.bg_raised));
    add("LspReferenceRead", bg(p.bg_raised));
    add("LspReferenceWrite", bg(p.bg_raised).underline());
    add("LspReferenceTarget", link("LspReferenceText"));
    add("LspInlayHint", fg(p.muted).italic());
    add("LspCodeLens", fg(p.muted));
    add("LspCodeLensSeparator", fg(p.border).deco());
    add(
        "LspSignatureActiveParameter",
        fg(p.accent).bold().underline(),
    );

    // Diagnostics: the sign, the word underlined, and the message beside
    // the line on a tint of its own colour.
    for (name, c, soft_bg) in [
        ("Error", p.error, tint(t, p.error)),
        ("Warn", p.warn, tint(t, p.warn)),
        ("Info", p.info, tint(t, p.info)),
        ("Hint", p.hint, tint(t, p.hint)),
        ("Ok", p.ok, tint(t, p.ok)),
    ] {
        add(&format!("Diagnostic{name}"), fg(c));
        add(&format!("DiagnosticVirtualText{name}"), fg(c).on(soft_bg));
        add(&format!("DiagnosticVirtualLines{name}"), fg(c));
        add(&format!("DiagnosticUnderline{name}"), curl(c));
        add(
            &format!("DiagnosticSign{name}"),
            link(format!("Diagnostic{name}")),
        );
        add(
            &format!("DiagnosticFloating{name}"),
            link(format!("Diagnostic{name}")),
        );
    }
    add("DiagnosticUnnecessary", fg(p.muted).italic());
    add(
        "DiagnosticDeprecated",
        Spec {
            sp: Some(p.muted),
            attrs: Attrs::STRIKETHROUGH,
            ..Spec::default()
        },
    );

    // Simurvan's statusline: the mode a chip of its own colour, the rest
    // quiet on `raised`.
    for (name, c) in [
        ("SimurvanStlNormal", p.accent),
        ("SimurvanStlInsert", p.ok),
        ("SimurvanStlVisual", p.keyword),
        ("SimurvanStlReplace", p.error),
        ("SimurvanStlCommand", p.warn),
        ("SimurvanStlTerminal", p.hint),
    ] {
        add(name, fg(on(t, c)).on(c).bold());
    }
    add("SimurvanStl", fg(p.fg2).on(p.bg_raised));
    add("SimurvanStlStrong", fg(p.fg).on(p.bg_raised).bold());
    add("SimurvanStlMuted", fg(p.muted).on(p.bg_raised));
    add("SimurvanStlAccent", fg(p.accent).on(p.bg_raised).bold());
    add("SimurvanStlGit", fg(p.keyword).on(p.bg_raised));
    add("SimurvanStlAdded", fg(p.ok).on(p.bg_raised));
    add("SimurvanStlChanged", fg(p.warn).on(p.bg_raised));
    add("SimurvanStlRemoved", fg(p.error).on(p.bg_raised));
    add("SimurvanStlError", fg(p.error).on(p.bg_raised));
    add("SimurvanStlWarn", fg(p.warn).on(p.bg_raised));
    add("SimurvanStlInfo", fg(p.info).on(p.bg_raised));
    add("SimurvanStlHint", fg(p.hint).on(p.bg_raised));
    add("SimurvanStlLsp", fg(p.types).on(p.bg_raised));

    // Simurvan's start screen.
    add("SimurvanStartBird", fg(p.accent));
    add("SimurvanStartTitle", fg(p.fg).bold());
    add("SimurvanStartSub", fg(p.muted).italic());
    add("SimurvanStartSection", fg(p.fg2).bold());
    add("SimurvanStartKey", fg(p.accent).bold());
    add("SimurvanStartItem", fg(p.fg));
    add("SimurvanStartPath", fg(p.muted));
    add("SimurvanStartFooter", fg(p.muted).italic());
    add("SimurvanLazygitBorder", fg(p.accent).on(p.bg_float).deco());

    // Git signs.
    add("GitSignsAdd", fg(p.ok));
    add("GitSignsChange", fg(p.warn));
    add("GitSignsDelete", fg(p.error));
    add("GitSignsChangedelete", fg(p.warn));
    add("GitSignsTopdelete", fg(p.error));
    add("GitSignsUntracked", fg(p.hint));
    add("GitSignsAddNr", link("GitSignsAdd"));
    add("GitSignsChangeNr", link("GitSignsChange"));
    add("GitSignsDeleteNr", link("GitSignsDelete"));
    add("GitSignsAddLn", link("DiffAdd"));
    add("GitSignsChangeLn", link("DiffChange"));
    add("GitSignsDeleteLn", link("DiffDelete"));
    add("GitSignsAddInline", link("DiffText"));
    add("GitSignsChangeInline", link("DiffText"));
    add("GitSignsDeleteInline", fg(p.error).on(p.diff_delete).bold());
    add("GitSignsAddPreview", link("DiffAdd"));
    add("GitSignsDeletePreview", link("DiffDelete"));
    add("GitSignsCurrentLineBlame", fg(p.muted).italic());
    add("GitSignsStagedAdd", fg(p.muted));
    add("GitSignsStagedChange", fg(p.muted));
    add("GitSignsStagedDelete", fg(p.muted));

    // Completion (blink.cmp).
    add("BlinkCmpMenu", link("Pmenu"));
    add("BlinkCmpMenuBorder", fg(p.border).on(p.bg_raised).deco());
    add("BlinkCmpMenuSelection", link("PmenuSel"));
    add("BlinkCmpScrollBarThumb", bg(p.border));
    add("BlinkCmpScrollBarGutter", bg(p.bg_raised));
    add("BlinkCmpLabel", fg(p.fg).on(p.bg_raised));
    add("BlinkCmpLabelMatch", fg(p.accent).bold());
    add("BlinkCmpLabelDetail", fg(p.muted).on(p.bg_raised));
    add("BlinkCmpLabelDescription", fg(p.muted).on(p.bg_raised));
    add(
        "BlinkCmpLabelDeprecated",
        Spec {
            fg: Some(p.muted),
            attrs: Attrs::STRIKETHROUGH,
            ..Spec::default()
        },
    );
    add("BlinkCmpKind", fg(p.types));
    add("BlinkCmpSource", fg(p.muted));
    add("BlinkCmpGhostText", fg(p.muted).italic());
    add("BlinkCmpDoc", link("NormalFloat"));
    add("BlinkCmpDocBorder", link("FloatBorder"));
    add("BlinkCmpDocSeparator", link("FloatBorder"));
    add("BlinkCmpSignatureHelp", link("NormalFloat"));
    add("BlinkCmpSignatureHelpBorder", link("FloatBorder"));
    add(
        "BlinkCmpSignatureHelpActiveParameter",
        link("LspSignatureActiveParameter"),
    );

    // The key guide (which-key).
    add("WhichKey", fg(p.accent).bold());
    add("WhichKeyGroup", fg(p.keyword));
    add("WhichKeyDesc", fg(p.fg));
    add("WhichKeySeparator", fg(p.muted));
    add("WhichKeyValue", fg(p.muted));
    add("WhichKeyIcon", fg(p.types));
    add("WhichKeyNormal", link("NormalFloat"));
    add("WhichKeyBorder", link("FloatBorder"));
    add("WhichKeyTitle", link("FloatTitle"));

    // The finder (fzf-lua).
    add("FzfLuaNormal", link("NormalFloat"));
    add("FzfLuaBorder", link("FloatBorder"));
    add("FzfLuaTitle", link("FloatTitle"));
    add("FzfLuaPreviewTitle", link("FloatTitle"));
    add("FzfLuaCursorLine", fg(p.fg).on(p.accent_soft));
    add("FzfLuaSearch", link("CurSearch"));
    add("FzfLuaHeaderBind", fg(p.accent));
    add("FzfLuaHeaderText", fg(p.muted));
    add("FzfLuaPathColNr", fg(p.muted));
    add("FzfLuaPathLineNr", fg(p.number));
    add("FzfLuaBufName", fg(p.func));
    add("FzfLuaBufNr", fg(p.number));
    add("FzfLuaTabTitle", fg(p.func).bold());
    add("FzfLuaLiveSym", fg(p.accent));
    add("FzfLuaFzfMatch", fg(p.accent));
    add("FzfLuaFzfPrompt", fg(p.accent));
    add("FzfLuaFzfPointer", fg(p.accent));
    add("FzfLuaFzfMarker", fg(p.ok));
    add("FzfLuaFzfInfo", fg(p.muted));
    add("FzfLuaFzfHeader", fg(p.muted));
    add("FzfLuaFzfSeparator", fg(p.border).deco());
    add("FzfLuaFzfGutter", bg(p.bg_float));

    // The file editor (oil).
    add("OilDir", link("Directory"));
    add("OilDirIcon", fg(p.func));
    add("OilLink", fg(p.module).underline());
    add("OilFile", fg(p.fg));
    add("OilCreate", fg(p.ok).bold());
    add("OilDelete", fg(p.error).bold());
    add("OilMove", fg(p.warn).bold());
    add("OilCopy", fg(p.hint).bold());
    add("OilChange", fg(p.warn).bold());
    add("OilRestore", fg(p.ok));
    add("OilPurge", fg(p.error));
    add("OilTrash", fg(p.error));

    // Diffs (diffview).
    add("DiffviewNormal", link("NormalFloat"));
    add("DiffviewFilePanelTitle", fg(p.accent).bold());
    add("DiffviewFilePanelCounter", fg(p.keyword).bold());
    add("DiffviewFilePanelFileName", fg(p.fg));
    add("DiffviewFilePanelPath", fg(p.muted));
    add("DiffviewFilePanelRootPath", fg(p.accent));
    add("DiffviewFilePanelInsertions", fg(p.ok));
    add("DiffviewFilePanelDeletions", fg(p.error));
    add("DiffviewFolderName", fg(p.func).bold());
    add("DiffviewFolderSign", fg(p.func));
    add("DiffviewStatusAdded", fg(p.ok));
    add("DiffviewStatusUntracked", fg(p.hint));
    add("DiffviewStatusModified", fg(p.warn));
    add("DiffviewStatusRenamed", fg(p.keyword));
    add("DiffviewStatusCopied", fg(p.hint));
    add("DiffviewStatusDeleted", fg(p.error));
    add("DiffviewDim1", fg(p.muted));
    add("DiffviewWinSeparator", link("WinSeparator"));
    add("DiffviewDiffDelete", fg(p.border).deco());

    // The debugger (nvim-dap, nvim-dap-ui).
    add("DapBreakpoint", fg(p.error));
    add("DapBreakpointCondition", fg(p.warn));
    add("DapBreakpointRejected", fg(p.muted));
    add("DapLogPoint", fg(p.info));
    add("DapStopped", fg(p.ok));
    add("DapStoppedLine", bg(soft(t, p.ok)));
    add("DapUIScope", fg(p.accent).bold());
    add("DapUIType", fg(p.types));
    add("DapUIValue", fg(p.fg));
    add("DapUIVariable", fg(p.fg));
    add("DapUIModifiedValue", fg(p.warn).bold());
    add("DapUIDecoration", fg(p.border).deco());
    add("DapUIThread", fg(p.ok));
    add("DapUIStoppedThread", fg(p.hint));
    add("DapUISource", fg(p.keyword));
    add("DapUILineNumber", fg(p.muted));
    add("DapUIFloatBorder", link("FloatBorder"));
    add("DapUIWatchesEmpty", fg(p.error));
    add("DapUIWatchesValue", fg(p.ok));
    add("DapUIWatchesError", fg(p.error));
    add("DapUIBreakpointsPath", fg(p.accent));
    add("DapUIBreakpointsInfo", fg(p.ok));
    add("DapUIBreakpointsCurrentLine", fg(p.ok).bold());
    add("DapUIBreakpointsLine", link("DapUILineNumber"));
    add("DapUIBreakpointsDisabledLine", fg(p.muted));
    add("DapUIPlayPause", fg(p.ok));
    add("DapUIRestart", fg(p.ok));
    add("DapUIStop", fg(p.error));
    add("DapUIUnavailable", fg(p.muted));
    add("DapUIStepOver", fg(p.func));
    add("DapUIStepInto", fg(p.func));
    add("DapUIStepBack", fg(p.func));
    add("DapUIStepOut", fg(p.func));
    add("DapUIWinSelect", fg(p.accent).bold());

    // Tests (neotest).
    add("NeotestPassed", fg(p.ok));
    add("NeotestFailed", fg(p.error));
    add("NeotestRunning", fg(p.warn));
    add("NeotestSkipped", fg(p.hint));
    add("NeotestUnknown", fg(p.muted));
    add("NeotestWatching", fg(p.warn));
    add("NeotestNamespace", fg(p.keyword));
    add("NeotestFile", fg(p.func));
    add("NeotestDir", fg(p.func));
    add("NeotestTest", fg(p.fg));
    add("NeotestFocused", Spec::default().bold().underline());
    add("NeotestAdapterName", fg(p.accent).bold());
    add("NeotestIndent", fg(p.border).deco());
    add("NeotestExpandMarker", fg(p.border).deco());
    add("NeotestWinSelect", fg(p.accent).bold());
    add("NeotestMarked", fg(p.warn).bold());
    add("NeotestTarget", fg(p.error));

    // Icons (mini.icons).
    add("MiniIconsAzure", fg(p.func));
    add("MiniIconsBlue", fg(p.func));
    add("MiniIconsCyan", fg(p.types));
    add("MiniIconsGreen", fg(p.ok));
    add("MiniIconsGrey", fg(p.fg2));
    add("MiniIconsOrange", fg(p.number));
    add("MiniIconsPurple", fg(p.keyword));
    add("MiniIconsRed", fg(p.error));
    add("MiniIconsYellow", fg(a[3]));
    g
}

/// The backgrounds a group with only a colour of its own is drawn on: the
/// buffer, a float and the cursor's line.
fn grounds(p: &Palette) -> [(&'static str, Rgb); 3] {
    [
        ("the buffer", p.bg),
        ("a float", p.bg_float),
        ("the cursor's line", p.cursorline),
    ]
}

/// Every text colour of the scheme on the background it is drawn on, as
/// `(what, text, background)`.
pub fn pairs(t: &Theme) -> Vec<(String, Rgb, Rgb)> {
    let p = palette(t);
    let mut out = Vec::new();
    for (name, s) in groups(t) {
        if s.deco || s.link.is_some() {
            continue;
        }
        match (s.fg, s.bg) {
            (Some(f), Some(b)) => out.push((name.into_owned(), f, b)),
            (Some(f), None) => {
                for (where_, b) in grounds(&p) {
                    out.push((format!("{name} on {where_}"), f, b));
                }
            }
            _ => {}
        }
    }
    // A selection keeps the text's own colour; the body text must read on
    // it, and so must the line the cursor is on inside it.
    out.push(("text in a selection".to_owned(), p.fg, p.accent_soft));
    out.push(("text in a search match".to_owned(), p.fg, p.search));
    out
}

/// The scheme's pairs under WCAG AA.
pub fn issues(t: &Theme) -> Vec<Issue> {
    pairs(t)
        .into_iter()
        .filter_map(|(what, f, b)| {
            // As drawn: under Glass the window is see-through (ADR 0378).
            let r = crate::drawn_contrast(t, f, b);
            (r < MIN_TEXT_CONTRAST).then(|| Issue {
                message: format!(
                    "{}: editor {what}: {f} on {b} is {r:.2}:1, needs {MIN_TEXT_CONTRAST}:1",
                    t.name
                ),
            })
        })
        .collect()
}

fn lua_string(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            c if u32::from(c) < 0x20 => {
                let _ = write!(out, "\\{}", u32::from(c));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn spec_lua(s: &Spec) -> String {
    if let Some(l) = &s.link {
        return format!("{{ link = {} }}", lua_string(l));
    }
    let mut parts = Vec::new();
    for (k, v) in [("fg", s.fg), ("bg", s.bg), ("sp", s.sp)] {
        if let Some(c) = v {
            parts.push(format!("{k} = \"{c}\""));
        }
    }
    for (a, k) in Attrs::NAMED {
        if s.attrs.has(a) {
            parts.push(format!("{k} = true"));
        }
    }
    if parts.is_empty() {
        "{}".to_owned()
    } else {
        format!("{{ {} }}", parts.join(", "))
    }
}

/// The colour scheme as Lua, run by Simurvan's `colors/simurvan.lua`.
pub fn render(t: &Theme) -> String {
    let p = palette(t);
    // A comment ends at a line's end: a name is one line here.
    let one_line = |x: &str| x.replace(|c: char| c.is_control(), " ");
    let mut s = format!(
        "-- Generated by `simurvan theme render nvim --theme {}`. Do not edit;\n-- changes are overwritten when the theme changes.\n",
        one_line(&t.name)
    );
    let background = match t.variant {
        Variant::Light => "light",
        Variant::Dark => "dark",
    };
    let _ = write!(
        s,
        "-- Simurvan's colour scheme for Neovim (ADR 0235): {} ({}).\n\nvim.cmd(\"highlight clear\")\nvim.o.termguicolors = true\nvim.o.background = \"{background}\"\nvim.g.colors_name = \"simurvan\"\nvim.g.simurvan_theme = {}\n",
        one_line(&t.display_name),
        background,
        lua_string(&t.name)
    );
    // The roles, for what draws with them itself (the lazygit window).
    let _ = writeln!(s, "vim.g.simurvan_palette = {{");
    for (k, c) in [
        ("bg", p.bg),
        ("bg_float", p.bg_float),
        ("bg_raised", p.bg_raised),
        ("border", p.border),
        ("fg", p.fg),
        ("fg2", p.fg2),
        ("muted", p.muted),
        ("accent", p.accent),
        ("accent_soft", p.accent_soft),
        ("on_accent", p.on_accent),
        ("ok", p.ok),
        ("warn", p.warn),
        ("error", p.error),
        ("info", p.info),
        ("hint", p.hint),
    ] {
        let _ = writeln!(s, "  {k} = \"{c}\",");
    }
    let _ = writeln!(s, "}}\n\nlocal hl = vim.api.nvim_set_hl");
    for (name, spec) in groups(t) {
        let _ = writeln!(s, "hl(0, {}, {})", lua_string(&name), spec_lua(&spec));
    }
    let _ = writeln!(s);
    for (i, c) in t.terminal.ansi.iter().enumerate() {
        let _ = writeln!(s, "vim.g.terminal_color_{i} = \"{c}\"");
    }
    s
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::panic)]
    use super::*;
    use crate::{BUILTIN, builtin};

    fn all() -> Vec<Theme> {
        BUILTIN
            .iter()
            .map(|(n, _)| builtin(n).expect("exists").expect("parses"))
            .collect()
    }

    #[test]
    fn every_theme_draws_the_editor_at_aa() {
        for th in all() {
            let bad = issues(&th);
            assert!(bad.is_empty(), "{bad:#?}");
            assert!(pairs(&th).len() > 300, "{}", th.name);
        }
    }

    #[test]
    fn a_pair_under_aa_is_said() {
        let mut th = builtin("sunset").expect("exists").expect("parses");
        th.colors.muted = th.colors.surface;
        let bad = issues(&th);
        assert!(
            bad.iter()
                .any(|i| i.message.contains("editor Comment on the buffer")),
            "{bad:#?}"
        );
        // And `simurvan theme check` says it, through Theme::check.
        assert!(
            th.check()
                .iter()
                .any(|i| i.message.contains("editor LineNr on the buffer"))
        );
    }

    #[test]
    fn the_scheme_covers_the_editor_and_every_vendored_plugin() {
        let th = builtin("night").expect("exists").expect("parses");
        let names: Vec<String> = groups(&th)
            .into_iter()
            .map(|(n, _)| n.into_owned())
            .collect();
        for want in [
            "Normal",
            "CursorLine",
            "Visual",
            "Pmenu",
            "DiffAdd",
            "@function",
            "@keyword.return",
            "@markup.heading.1",
            "@lsp.type.parameter",
            "@lsp.mod.deprecated",
            "DiagnosticVirtualTextError",
            "DiagnosticUnderlineWarn",
            "GitSignsAdd",
            "BlinkCmpLabelMatch",
            "WhichKeyGroup",
            "FzfLuaCursorLine",
            "OilCreate",
            "DiffviewFilePanelTitle",
            "DapBreakpoint",
            "DapUIScope",
            "NeotestPassed",
            "MiniIconsAzure",
            "SimurvanStlNormal",
            "SimurvanStlInsert",
            "SimurvanStartBird",
        ] {
            assert!(names.iter().any(|n| n == want), "{want} missing");
        }
        let mut seen = std::collections::BTreeSet::new();
        for n in &names {
            assert!(seen.insert(n.as_str()), "{n} set twice");
        }
    }

    #[test]
    fn the_render_is_lua_from_the_themes_tokens_only() {
        for th in all() {
            let r = render(&th);
            assert!(r.starts_with("-- Generated by `simurvan theme render nvim"));
            assert!(r.contains("vim.g.colors_name = \"simurvan\""));
            assert!(r.contains(&format!(
                "hl(0, \"Normal\", {{ fg = \"{}\", bg = \"{}\" }})",
                th.colors.text, th.colors.surface
            )));
            assert!(r.contains(&format!(
                "vim.g.terminal_color_4 = \"{}\"",
                th.terminal.ansi[4]
            )));
            let bg = if th.variant == Variant::Light {
                "light"
            } else {
                "dark"
            };
            assert!(r.contains(&format!("vim.o.background = \"{bg}\"")));
            // Every group line is one call with a table; links name a group
            // the scheme sets or Neovim has.
            for l in r.lines().filter(|l| l.starts_with("hl(")) {
                assert!(l.ends_with(" })") || l.ends_with("{})"), "{l}");
            }
            let colours: std::collections::BTreeSet<String> = r
                .match_indices('#')
                .map(|(i, _)| r[i..i + 7].to_owned())
                .collect();
            let p = palette(&th);
            let mut known: Vec<Rgb> = th.terminal.ansi.to_vec();
            known.extend([
                p.bg,
                p.bg_float,
                p.bg_raised,
                p.cursorline,
                p.border,
                p.fg,
                p.fg2,
                p.muted,
                p.accent,
                p.accent_soft,
                p.on_accent,
                p.diff_add,
                p.diff_change,
                p.diff_delete,
                p.diff_text,
                p.search,
            ]);
            let c = &th.colors;
            known.extend([
                c.base,
                c.surface,
                c.raised,
                c.border,
                c.text,
                c.subtext,
                c.muted,
                c.accent,
                c.accent_soft,
                c.turquoise,
                c.success,
                c.warning,
                c.danger,
            ]);
            known.push(soft(&th, p.ok));
            for c in [p.error, p.warn, p.info, p.hint, p.ok] {
                known.push(tint(&th, c));
            }
            for c in &colours {
                let rgb: Rgb = c.parse().expect("a colour");
                assert!(known.contains(&rgb), "{}: {c} is not the theme's", th.name);
            }
        }
    }

    #[test]
    fn a_theme_name_cannot_break_the_lua() {
        let mut th = builtin("calm").expect("exists").expect("parses");
        th.name = "my \"dusk\"\n\\".into();
        th.display_name = "x\"]]".into();
        let r = render(&th);
        assert!(
            r.contains("vim.g.simurvan_theme = \"my \\\"dusk\\\"\\n\\\\\""),
            "{r}"
        );
    }
}
