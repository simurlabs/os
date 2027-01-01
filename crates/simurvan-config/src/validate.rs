use crate::model::{Appearance, Apps, Keybindings, System, SystemConfig, Update};
use std::collections::BTreeSet;
use std::fmt;
use std::path::Path;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Severity {
    Warning,
    Error,
}

/// One finding about a config. `field` is a dotted path such as
/// `project[2].name` so editors and the CLI can point at it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Diagnostic {
    pub severity: Severity,
    pub field: String,
    pub message: String,
}

impl Diagnostic {
    fn error(field: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            severity: Severity::Error,
            field: field.into(),
            message: message.into(),
        }
    }
    fn warning(field: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            severity: Severity::Warning,
            field: field.into(),
            message: message.into(),
        }
    }
}

impl fmt::Display for Diagnostic {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let level = match self.severity {
            Severity::Error => "error",
            Severity::Warning => "warning",
        };
        write!(f, "{level}: {}: {}", self.field, self.message)
    }
}

const MAX_KEEP_SNAPSHOTS: u32 = 100;

/// Where a system.toml's own themes are looked for (ADR 0252): the account
/// the file belongs to, never the reader's when they differ (root under
/// `sudo`).
#[derive(Debug, Clone, Copy)]
pub enum OwnThemes<'a> {
    /// The reader's own folder (`$XDG_CONFIG_HOME/simurvan/themes`).
    Reader,
    /// A read with the reader's own rights: the reader's folder, and the
    /// `themes` folder beside the system.toml read (a copy elsewhere still
    /// names the reader's themes).
    Beside(&'a Path),
    /// Beside a system.toml a more privileged reader reads for `uid`: a
    /// theme counts when its file is a regular file `uid` owns. Nothing is
    /// followed or read, as for the file itself.
    OwnedBy(&'a Path, u32),
}

impl OwnThemes<'_> {
    /// Whether `name` is a theme `roots` can wear besides a built-in one.
    /// With the reader's own rights: one that reads, of one's own or
    /// installed ([`simurvan_theme::Roots::resolve`], ADR 0418), so an
    /// installed theme that does not read is no theme (Greptile on #512).
    /// For another account: an installed theme's folder is there, and
    /// nothing of it read, as for the owner's own.
    fn has(self, roots: &simurvan_theme::Roots, name: &str) -> bool {
        match self {
            Self::Reader => matches!(roots.resolve(name, false), Some(Ok(_))),
            Self::Beside(config) => {
                Self::Reader.has(roots, name)
                    || config.parent().is_some_and(|d| {
                        matches!(simurvan_theme::own_in(&d.join("themes"), name), Some(Ok(_)))
                    })
            }
            Self::OwnedBy(config, uid) => {
                use std::os::unix::fs::MetadataExt as _;
                if simurvan_theme::is_installed_in(&roots.share, name) {
                    return true;
                }
                simurvan_theme::own_name_ok(name)
                    && config.parent().is_some_and(|d| {
                        let dir = d.join("themes");
                        let own =
                            |p: &Path| std::fs::symlink_metadata(p).is_ok_and(|m| m.uid() == uid);
                        let is_dir_of_uid = |p: &Path| {
                            own(p) && std::fs::symlink_metadata(p).is_ok_and(|m| m.is_dir())
                        };
                        let is_file_of_uid = |p: &Path| {
                            std::fs::symlink_metadata(p)
                                .is_ok_and(|m| m.is_file() && m.uid() == uid)
                        };
                        // A theme folder holding theme.toml (ADR 0381),
                        // theme.json (ADR 0354) or colors.toml (ADR 0283),
                        // or a single file from before (ADR 0252), the
                        // owner's either way; the files the lookup itself
                        // takes, none of them read.
                        let folder = dir.join(name);
                        let theme_file = [
                            simurvan_theme::THEME_FILE,
                            simurvan_theme::manifest::MANIFEST_FILE,
                            simurvan_theme::COLORS_FILE,
                        ]
                        .iter()
                        .any(|f| is_file_of_uid(&folder.join(f)));
                        is_dir_of_uid(&dir)
                            && ((is_dir_of_uid(&folder) && theme_file)
                                || is_file_of_uid(&dir.join(format!("{name}.toml"))))
                    })
            }
        }
    }
}

impl SystemConfig {
    /// Run every semantic rule and return all findings, errors first.
    pub fn validate(&self) -> Vec<Diagnostic> {
        self.validate_with(OwnThemes::Reader)
    }

    /// [`SystemConfig::validate`], with the person's own themes looked for
    /// where `own` says (ADR 0252).
    pub fn validate_with(&self, own: OwnThemes<'_>) -> Vec<Diagnostic> {
        let mut out = Vec::new();

        if self.schema_version != crate::SCHEMA_VERSION {
            out.push(Diagnostic::error(
                "schema_version",
                format!(
                    "this build understands schema_version = {}, found {}",
                    crate::SCHEMA_VERSION,
                    self.schema_version
                ),
            ));
        }

        self.validate_system(&mut out);
        self.validate_appearance(&mut out, own, &simurvan_theme::Roots::here());
        self.validate_keybindings(&mut out);
        self.validate_apps(&mut out);
        validate_update(&self.update, &mut out);
        self.validate_projects(&mut out);
        self.not_applied_yet(&mut out);

        out.sort_by_key(|d| std::cmp::Reverse(d.severity));
        out
    }

    fn validate_system(&self, out: &mut Vec<Diagnostic>) {
        if let Some(tz) = &self.system.timezone {
            if !is_plausible_tz(tz) {
                out.push(Diagnostic::error(
                    "system.timezone",
                    format!("`{tz}` is not an IANA zone like `Asia/Tehran`, `UTC` or `CET`"),
                ));
            } else if zone_missing(Path::new(ZONEINFO), tz) {
                out.push(Diagnostic::error(
                    "system.timezone",
                    format!("`{tz}` is not a time zone on this system (none in {ZONEINFO})"),
                ));
            }
        }
        if self.system.locale.trim().is_empty() {
            out.push(Diagnostic::error("system.locale", "must not be empty"));
        }
        if self.system.keyboard_layouts.is_empty() {
            out.push(Diagnostic::error(
                "system.keyboard_layouts",
                "at least one layout is required",
            ));
        }
        let mut seen = BTreeSet::new();
        for (i, l) in self.system.keyboard_layouts.iter().enumerate() {
            let field = format!("system.keyboard_layouts[{i}]");
            if !l.chars().all(|c| c.is_ascii_lowercase() || c == '_') || l.is_empty() {
                out.push(Diagnostic::error(
                    field,
                    format!("`{l}` is not an XKB layout name"),
                ));
            } else if !seen.insert(l) {
                out.push(Diagnostic::warning(field, format!("`{l}` is listed twice")));
            }
        }
    }

    fn validate_appearance(
        &self,
        out: &mut Vec<Diagnostic>,
        own: OwnThemes<'_>,
        roots: &simurvan_theme::Roots,
    ) {
        let a = &self.appearance;
        if !(6..=32).contains(&a.font_size) {
            out.push(Diagnostic::error(
                "appearance.font_size",
                format!("must be between 6 and 32, found {}", a.font_size),
            ));
        }
        if a.gaps > 64 {
            out.push(Diagnostic::error(
                "appearance.gaps",
                format!("must be at most 64, found {}", a.gaps),
            ));
        }
        // The theme setup-user renders (ADR 0064): a typo must not quietly
        // become the default theme.
        let theme = simurvan_theme::canonical(&a.theme);
        // One of the person's own (ADR 0252) or an installed one (ADR
        // 0418) counts too.
        if !simurvan_theme::is_builtin(theme) && !own.has(roots, theme) {
            let names: Vec<&str> = simurvan_theme::BUILTIN.iter().map(|(n, _)| *n).collect();
            out.push(Diagnostic::error(
                "appearance.theme",
                format!(
                    "`{}` is neither a built-in theme (have: {}), an installed one, nor one of your own",
                    a.theme,
                    names.join(", ")
                ),
            ));
        }
        if a.font.trim().is_empty() {
            out.push(Diagnostic::error("appearance.font", "must not be empty"));
        }
    }

    fn validate_keybindings(&self, out: &mut Vec<Diagnostic>) {
        let mut chords: BTreeSet<String> = BTreeSet::new();
        for (action, chord) in &self.keybindings.overrides {
            let field = format!("keybindings.overrides.\"{action}\"");
            if !is_action_id(action) {
                out.push(Diagnostic::error(
                    field.clone(),
                    "action ids look like `palette.open` (lowercase words joined by dots)",
                ));
            }
            match normalize_chord(chord) {
                Ok(norm) => {
                    if !chords.insert(norm.clone()) {
                        out.push(Diagnostic::error(
                            field,
                            format!("chord `{chord}` is bound to more than one action"),
                        ));
                    }
                }
                Err(msg) => out.push(Diagnostic::error(field, msg)),
            }
        }
    }

    fn validate_apps(&self, out: &mut Vec<Diagnostic>) {
        for (name, value) in [
            ("apps.terminal", &self.apps.terminal),
            ("apps.editor", &self.apps.editor),
            ("apps.browser", &self.apps.browser),
        ] {
            if value.trim().is_empty() {
                out.push(Diagnostic::error(name, "must not be empty"));
            }
        }
    }

    fn validate_projects(&self, out: &mut Vec<Diagnostic>) {
        let mut names = BTreeSet::new();
        for (i, p) in self.projects.iter().enumerate() {
            let base = format!("project[{i}]");
            if !is_project_name(&p.name) {
                out.push(Diagnostic::error(
                    format!("{base}.name"),
                    format!("`{}` must be 1-32 chars of a-z, 0-9 and `-`", p.name),
                ));
            } else if !names.insert(p.name.as_str()) {
                out.push(Diagnostic::error(
                    format!("{base}.name"),
                    format!("project `{}` is defined twice", p.name),
                ));
            }
            let path = p.path.to_string_lossy();
            if !(p.path.is_absolute() || path.starts_with("~/")) {
                out.push(Diagnostic::error(
                    format!("{base}.path"),
                    "must be absolute or start with `~/`",
                ));
            }
            if let Some(icon) = &p.icon
                && !is_icon_name(icon)
            {
                out.push(Diagnostic::error(
                    format!("{base}.icon"),
                    format!("`{icon}` must be 1-48 chars of a-z, 0-9 and `-`"),
                ));
            }
            for (j, t) in p.terminals.iter().enumerate() {
                if t.trim().is_empty() {
                    out.push(Diagnostic::error(
                        format!("{base}.terminals[{j}]"),
                        "must not be empty",
                    ));
                }
            }
        }
    }
}

fn validate_update(u: &Update, out: &mut Vec<Diagnostic>) {
    if !u.snapshot_before_update {
        out.push(Diagnostic::warning(
            "update.snapshot_before_update",
            "disabled: updates can no longer be rolled back automatically",
        ));
    }
    if u.keep_snapshots == 0 || u.keep_snapshots > MAX_KEEP_SNAPSHOTS {
        out.push(Diagnostic::error(
            "update.keep_snapshots",
            format!(
                "must be between 1 and {MAX_KEEP_SNAPSHOTS}, found {}",
                u.keep_snapshots
            ),
        ));
    }
}

/// Keys `system.toml` validates that nothing applies yet (ROADMAP phase 2,
/// audit RC-5), each with where that setting lives today. Only
/// `appearance.theme`, `appearance.reduced_motion`, `theme.strict`,
/// `update.snapshot_before_update`, `update.keep_snapshots` and a
/// project's `name`, `path` and `icon` ([`PROJECT_READ`]) are read outside
/// this crate.
const NOT_APPLIED: [(&str, &str); 11] = [
    (
        "system.timezone",
        "the machine's zone is set with `sudo timedatectl set-timezone <zone>`",
    ),
    (
        "system.locale",
        "the language is set with `sudo localectl set-locale LANG=<locale>`",
    ),
    (
        "system.keyboard_layouts",
        "layouts are set in the desktop's `input` section, `~/.config/simurvan/input.lua` (docs/CONFIG.md)",
    ),
    (
        "appearance.font",
        "the terminal's font is set in `~/.config/foot/foot.ini`",
    ),
    (
        "appearance.font_size",
        "the terminal's font size is set in `~/.config/foot/foot.ini`",
    ),
    (
        "appearance.gaps",
        "gaps are set in the desktop's `look` section, `~/.config/simurvan/look.lua` (docs/CONFIG.md)",
    ),
    (
        "keybindings.modifier",
        "keys are set in the desktop's `keys` section, `~/.config/simurvan/keys.lua` (docs/KEYBINDINGS.md)",
    ),
    (
        "keybindings.overrides",
        "keys are set in the desktop's `keys` section, `~/.config/simurvan/keys.lua` (docs/KEYBINDINGS.md)",
    ),
    (
        "apps.terminal",
        "the desktop's terminal is chosen in Default apps (the menu's Settings, or `simurvan defaults set terminal APP`, ADR 0259)",
    ),
    (
        "apps.editor",
        "the desktop's editor is chosen in Default apps (the menu's Settings, or `simurvan defaults set editor APP`, ADR 0259)",
    ),
    (
        "apps.browser",
        "the desktop's browser is chosen in Default apps (the menu's Settings, or `simurvan defaults set browser APP`, ADR 0259)",
    ),
];

/// What the Project Rail does with a `[[project]]` today: `simurvan project
/// list` gives it the `name`, `path` and `icon` only, and opening a project
/// starts one terminal in its folder (audit RX-CL-3). Its `terminals`,
/// `open_editor` and `browser_profile` are not read.
const PROJECT_READ: &str = "the Project Rail reads a project's `name`, `path` and `icon` only, and opens one terminal in its folder";

/// Where the channel is chosen (ADR 0374): this key is not read.
const CHANNEL_LIVES: &str = "the channel is chosen in the menu's Channel page or with `simurvan channel set stable|rc|edge`";

impl SystemConfig {
    /// Audit RC-5: a key that is validated but applied by nothing said
    /// "ok" for an edit that changed nothing. Each such key set off its
    /// default is a warning that names it and where the setting lives
    /// today; at its default it says nothing, so the shipped example and
    /// a fresh file stay warning-free.
    fn not_applied_yet(&self, out: &mut Vec<Diagnostic>) {
        let (s, a, k, p) = (
            System::default(),
            Appearance::default(),
            Keybindings::default(),
            Apps::default(),
        );
        let off_default = [
            self.system.timezone != s.timezone,
            self.system.locale != s.locale,
            self.system.keyboard_layouts != s.keyboard_layouts,
            self.appearance.font != a.font,
            self.appearance.font_size != a.font_size,
            self.appearance.gaps != a.gaps,
            self.keybindings.modifier != k.modifier,
            self.keybindings.overrides != k.overrides,
            self.apps.terminal != p.terminal,
            self.apps.editor != p.editor,
            self.apps.browser != p.browser,
        ];
        let channel_off = self.update.channel != Update::default().channel;
        let unapplied: Vec<(String, u8, &str)> = NOT_APPLIED
            .iter()
            .zip(off_default)
            .filter(|(_, off)| *off)
            .map(|(&(field, today), _)| (field.to_owned(), 2, today))
            .chain(channel_off.then(|| ("update.channel".to_owned(), 2, CHANNEL_LIVES)))
            .chain(self.projects.iter().enumerate().flat_map(|(i, p)| {
                let set = [
                    ("terminals", !p.terminals.is_empty()),
                    ("open_editor", p.open_editor),
                    ("browser_profile", p.browser_profile.is_some()),
                ];
                set.into_iter()
                    .filter(|(_, on)| *on)
                    .map(move |(key, _)| (format!("project[{i}].{key}"), 4, PROJECT_READ))
            }))
            .collect();
        for (field, phase, today) in unapplied {
            // A key that is wrong is said as an error first; that it is
            // not applied yet matters once it is right. The error may be
            // on a sub-key (`appearance.x.y`) or on a list item
            // (`system.keyboard_layouts[1]`, audit RX-CL-7).
            let in_error = out.iter().any(|d| {
                d.severity == Severity::Error
                    && (d.field == field
                        || d.field.starts_with(&format!("{field}."))
                        || d.field.starts_with(&format!("{field}[")))
            });
            if !in_error {
                out.push(not_applied(&field, phase, today));
            }
        }
    }
}

/// The warning for a key nothing reads yet, until ROADMAP's `phase`.
fn not_applied(field: &str, phase: u8, today: &str) -> Diagnostic {
    Diagnostic::warning(
        field,
        format!(
            "not applied yet: Simurvan does not read this key yet (docs/ROADMAP.md, phase {phase}); {today}"
        ),
    )
}

/// The directories directly under `/usr/share/zoneinfo` that hold zones;
/// on their own they name no zone.
const ZONE_REGIONS: &[&str] = &[
    "Africa",
    "America",
    "Antarctica",
    "Arctic",
    "Asia",
    "Atlantic",
    "Australia",
    "Brazil",
    "Canada",
    "Chile",
    "Etc",
    "Europe",
    "Indian",
    "Mexico",
    "Pacific",
    "US",
];

fn is_plausible_tz(tz: &str) -> bool {
    let parts: Vec<&str> = tz.split('/').collect();
    // Single-part names (`UTC`, `GMT`, `EST5EDT`, `Japan`) are zones too;
    // only a bare region directory is not.
    (parts.len() >= 2 || !ZONE_REGIONS.contains(&tz))
        && parts.iter().all(|p| {
            !p.is_empty()
                && p.chars()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '+'))
        })
        && parts[0].starts_with(|c: char| c.is_ascii_uppercase())
}

/// Where the compiled zones are (tzdata), as the installer reads them.
const ZONEINFO: &str = "/usr/share/zoneinfo";

/// A plausible zone that `zoneinfo` does not hold as a compiled zone (its
/// file starts with `TZif`, like the installer's check): a typo such as
/// `Asia/Tehrn`. Without a `zoneinfo` directory nothing can be told, so
/// nothing is missing. `tz` has passed [`is_plausible_tz`]: no `.`, no
/// leading `/`.
fn zone_missing(zoneinfo: &Path, tz: &str) -> bool {
    use std::io::Read as _;
    if !zoneinfo.is_dir() {
        return false;
    }
    let mut magic = [0_u8; 4];
    !(std::fs::File::open(zoneinfo.join(tz))
        .and_then(|mut f| f.read_exact(&mut magic))
        .is_ok()
        && &magic == b"TZif")
}

fn is_action_id(s: &str) -> bool {
    let parts: Vec<&str> = s.split('.').collect();
    parts.len() >= 2
        && parts.iter().all(|p| {
            !p.is_empty()
                && p.chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        })
}

fn is_project_name(s: &str) -> bool {
    (1..=32).contains(&s.len())
        && s.chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        && !s.starts_with('-')
        && !s.ends_with('-')
}

fn is_icon_name(s: &str) -> bool {
    (1..=48).contains(&s.len())
        && s.chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

const MODIFIERS: [&str; 4] = ["MOD", "SHIFT", "CTRL", "ALT"];

/// The OS key by its own names: written `MOD`, which `keybindings.modifier`
/// makes Super or Alt.
const OS_KEY_NAMES: [&str; 2] = ["SUPER", "WIN"];

/// Normalize a chord like `mod+shift+Return` to `MOD+SHIFT+RETURN` so two
/// spellings of the same chord compare equal. Modifiers are sorted into a
/// canonical order; exactly one non-modifier key is required. `+` joins the
/// parts, so the plus key is written `Plus`.
fn normalize_chord(chord: &str) -> Result<String, String> {
    let parts: Vec<String> = chord
        .split('+')
        .map(|p| p.trim().to_ascii_uppercase())
        .collect();
    if parts.iter().any(String::is_empty) {
        if parts.len() > 1 && parts.last().is_some_and(String::is_empty) {
            return Err(format!(
                "`{chord}` has an empty part; the + key is written `Plus`, as in `MOD+Plus`"
            ));
        }
        return Err(format!("`{chord}` has an empty part"));
    }
    if let Some(os) = parts.iter().find(|p| OS_KEY_NAMES.contains(&p.as_str())) {
        return Err(format!(
            "`{chord}`: write `{os}` as `MOD`; keybindings.modifier sets what MOD is (super or alt)"
        ));
    }
    let (mods, keys): (Vec<_>, Vec<_>) = parts
        .into_iter()
        .partition(|p| MODIFIERS.contains(&p.as_str()));
    if keys.len() != 1 {
        return Err(format!("`{chord}` must have exactly one non-modifier key"));
    }
    if mods.is_empty() {
        return Err(format!(
            "`{chord}` has no modifier; bare keys would break typing"
        ));
    }
    let mut ordered: Vec<&str> = MODIFIERS
        .iter()
        .copied()
        .filter(|m| mods.iter().any(|x| x == m))
        .collect();
    if ordered.len() != mods.len() {
        return Err(format!("`{chord}` repeats a modifier"));
    }
    ordered.push(&keys[0]);
    Ok(ordered.join("+"))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// ADR 0418, Greptile on #512: an installed theme is a valid
    /// `appearance.theme` when it reads; one whose file does not read is
    /// an error with the reader's own rights, as it is left out of the
    /// list and cannot be worn. Read for another account, an installed
    /// theme counts when its folder is there, nothing of it read, as for
    /// the owner's own themes.
    #[test]
    #[allow(clippy::expect_used)]
    fn an_installed_theme_counts_only_when_it_reads() {
        use std::os::unix::fs::MetadataExt as _;
        let dir = tempfile::tempdir().expect("tmp");
        let roots = simurvan_theme::Roots {
            own: Some(dir.path().join("own")),
            share: dir.path().join("share"),
        };
        let glade = roots.share.join("glade");
        std::fs::create_dir_all(&glade).expect("dir");
        std::fs::write(
            glade.join("theme.toml"),
            "name = \"glade\"\n[seed]\nbase = \"#2D353B\"\ntext = \"#EBDEC1\"\naccent = \"#A7C080\"\nmode = \"dark\"\n",
        )
        .expect("write");
        std::fs::create_dir_all(roots.share.join("broken")).expect("dir");
        std::fs::write(roots.share.join("broken/theme.toml"), "name =\n").expect("write");
        let path = dir.path().join("system.toml");
        std::fs::write(&path, "").expect("write");
        let uid = std::fs::metadata(&path).expect("meta").uid();
        let theme_errors = |theme: &str, own: OwnThemes<'_>| {
            let c = SystemConfig::from_toml_str(&format!(
                "schema_version = 1\n[appearance]\ntheme = \"{theme}\"\n"
            ))
            .expect("parse");
            let mut out = Vec::new();
            c.validate_appearance(&mut out, own, &roots);
            out.iter().filter(|d| d.field == "appearance.theme").count()
        };
        for own in [OwnThemes::Reader, OwnThemes::Beside(&path)] {
            assert_eq!(theme_errors("glade", own), 0, "{own:?}");
            assert_eq!(theme_errors("broken", own), 1, "{own:?}");
            assert_eq!(theme_errors("gone", own), 1, "{own:?}");
        }
        let owned = OwnThemes::OwnedBy(&path, uid);
        assert_eq!(theme_errors("glade", owned), 0);
        assert_eq!(theme_errors("broken", owned), 0);
        assert_eq!(theme_errors("gone", owned), 1);
    }

    fn not_applied_fields(c: &SystemConfig) -> Vec<String> {
        c.validate()
            .into_iter()
            .filter(|d| d.message.starts_with("not applied yet: "))
            .map(|d| d.field)
            .collect()
    }

    /// Audit RC-5: every validated key nothing applies, set off its
    /// default, is a warning naming the key and where the setting lives
    /// today; the keys Simurvan applies (theme, snapshots, projects) and
    /// every default say nothing.
    #[test]
    #[allow(
        clippy::expect_used,
        reason = "a fixture that does not parse fails the test loudly"
    )]
    fn a_key_nothing_applies_yet_warns_where_it_lives_today() {
        let text = r#"
schema_version = 1
[system]
timezone = "UTC"
locale = "de_DE.UTF-8"
keyboard_layouts = ["us", "de"]
[appearance]
theme = "lapis"
font = "Inter"
font_size = 12
gaps = 4
[keybindings]
modifier = "alt"
[keybindings.overrides]
"terminal.open" = "MOD+T"
[apps]
terminal = "kitty"
editor = "hx"
browser = "firefox"
[update]
channel = "testing"
snapshot_before_update = true
keep_snapshots = 3
[[project]]
name = "os"
path = "~/os"
"#;
        let c = SystemConfig::from_toml_str(text).expect("parse");
        let mut want: Vec<String> = NOT_APPLIED.iter().map(|(f, _)| (*f).to_owned()).collect();
        want.push("update.channel".to_owned());
        assert_eq!(not_applied_fields(&c), want);
        for d in c.validate() {
            assert_eq!(d.severity, Severity::Warning, "{d}");
            assert!(d.message.contains("docs/ROADMAP.md"), "{d}");
        }
        let said = |field: &str| {
            c.validate()
                .into_iter()
                .find(|d| d.field == field)
                .map(|d| d.to_string())
                .unwrap_or_default()
        };
        assert!(said("system.timezone").contains("timedatectl set-timezone"));
        assert!(said("apps.browser").contains("simurvan defaults set browser"));
        assert!(said("update.channel").contains("simurvan channel set"));
        let defaults = SystemConfig::from_toml_str("schema_version = 1\n").expect("parse");
        assert_eq!(not_applied_fields(&defaults), Vec::<String>::new());
        let applied = SystemConfig::from_toml_str(
            "schema_version = 1\n[appearance]\ntheme = \"lapis\"\n[update]\nkeep_snapshots = 3\n",
        )
        .expect("parse");
        assert_eq!(applied.validate(), Vec::new());
    }

    /// Audit RX-CL-3: a project's `terminals`, `open_editor` and
    /// `browser_profile` are validated but read by nothing (the Project
    /// Rail takes `name`, `path` and `icon`); set, each warns; unset, a
    /// project says nothing.
    #[test]
    #[allow(
        clippy::expect_used,
        reason = "a fixture that does not parse fails the test loudly"
    )]
    fn a_projects_unread_keys_warn_that_they_are_not_applied() {
        let c = SystemConfig::from_toml_str(
            r#"
schema_version = 1
[[project]]
name = "os"
path = "~/os"
icon = "code"
[[project]]
name = "web"
path = "~/web"
terminals = ["git status"]
open_editor = true
browser_profile = "work"
"#,
        )
        .expect("parse");
        assert_eq!(
            not_applied_fields(&c),
            [
                "project[1].terminals",
                "project[1].open_editor",
                "project[1].browser_profile"
            ]
        );
        for d in c.validate() {
            assert_eq!(d.severity, Severity::Warning, "{d}");
            assert!(d.message.contains("phase 4"), "{d}");
            assert!(d.message.contains("`name`, `path` and `icon` only"), "{d}");
        }
    }

    /// Audit RX-CL-7: a wrong item in a list key is its error alone, not
    /// also the "not applied yet" warning for the whole list.
    #[test]
    #[allow(
        clippy::expect_used,
        reason = "a fixture that does not parse fails the test loudly"
    )]
    fn a_wrong_list_item_is_an_error_alone() {
        let c = SystemConfig::from_toml_str(
            "schema_version = 1\n[system]\nkeyboard_layouts = [\"us\", \"DE\"]\n",
        )
        .expect("parse");
        let d = c.validate();
        assert_eq!(d.len(), 1, "{d:?}");
        assert_eq!(d[0].severity, Severity::Error, "{}", d[0]);
        assert_eq!(d[0].field, "system.keyboard_layouts[1]");
    }

    /// RC-5, ADR 0374: the old `nightly` reads as Edge, and like every
    /// channel off stable it says where the channel is really chosen.
    #[test]
    #[allow(
        clippy::expect_used,
        reason = "a fixture that does not parse fails the test loudly"
    )]
    fn a_nightly_channel_is_said_to_be_not_applied() {
        let c =
            SystemConfig::from_toml_str("schema_version = 1\n[update]\nchannel = \"nightly\"\n")
                .expect("parse");
        let d = c.validate();
        assert_eq!(d.len(), 1, "{d:?}");
        assert_eq!(d[0].field, "update.channel");
        assert!(d[0].message.starts_with("not applied yet: "), "{}", d[0]);
        assert!(!d[0].message.contains("may break"), "{}", d[0]);
        assert_eq!(c.update.channel, crate::model::Channel::Edge);
    }

    #[test]
    fn chord_normalization_is_order_and_case_insensitive() {
        assert_eq!(
            normalize_chord("shift+mod+return").ok(),
            normalize_chord("MOD+SHIFT+Return").ok()
        );
    }

    #[test]
    fn chord_rules() {
        assert!(normalize_chord("Return").is_err());
        assert!(normalize_chord("MOD+").is_err());
        assert!(normalize_chord("MOD+A+B").is_err());
        assert!(normalize_chord("MOD+MOD+A").is_err());
        assert!(normalize_chord("MOD+Space").is_ok());
    }

    #[test]
    fn tz_rules() {
        assert!(is_plausible_tz("Asia/Tehran"));
        assert!(is_plausible_tz("America/Argentina/Buenos_Aires"));
        assert!(is_plausible_tz("UTC"));
        assert!(!is_plausible_tz("tehran"));
        assert!(!is_plausible_tz("Asia/"));
        assert!(!is_plausible_tz("Asia/Teh ran"));
    }

    #[test]
    fn single_part_iana_zones_are_valid() {
        // Files directly under /usr/share/zoneinfo are zones too.
        for tz in [
            "GMT",
            "EST5EDT",
            "CET",
            "Japan",
            "Singapore",
            "Zulu",
            "Universal",
            "GMT+0",
            "NZ-CHAT",
        ] {
            assert!(is_plausible_tz(tz), "{tz}");
        }
        // A region directory alone is not a zone; lowercase is a typo.
        for tz in ["Asia", "Europe", "America", "Etc", "gmt"] {
            assert!(!is_plausible_tz(tz), "{tz}");
        }
    }

    #[test]
    fn a_zone_this_system_does_not_have_is_an_error() {
        // `Asia/Tehrn` looks like a zone; only zoneinfo knows it is not
        // one (audit RC-16). Checked where zoneinfo is installed.
        if !std::path::Path::new("/usr/share/zoneinfo/Asia/Tehran").is_file() {
            return;
        }
        let with = |tz: &str| {
            let c = SystemConfig {
                schema_version: crate::SCHEMA_VERSION,
                system: crate::model::System {
                    timezone: Some(tz.to_owned()),
                    ..Default::default()
                },
                appearance: crate::model::Appearance::default(),
                theme: crate::model::ThemeSettings::default(),
                keybindings: crate::model::Keybindings::default(),
                apps: crate::model::Apps::default(),
                update: Update::default(),
                projects: Vec::new(),
            };
            c.validate()
                .into_iter()
                .filter(|d| d.field == "system.timezone")
                .collect::<Vec<_>>()
        };
        let typo = with("Asia/Tehrn");
        assert_eq!(typo.len(), 1, "{typo:?}");
        assert_eq!(typo[0].severity, Severity::Error);
        assert!(
            typo[0].message.contains("Asia/Tehrn"),
            "{}",
            typo[0].message
        );
        // A real zone is no error; since RC-5 it is said to be not applied
        // yet (changed expected value: it was no diagnostic at all).
        for zone in ["Asia/Tehran", "UTC"] {
            let said = with(zone);
            assert_eq!(said.len(), 1, "{zone}: {said:?}");
            assert_eq!(said[0].severity, Severity::Warning, "{zone}");
            assert!(said[0].message.starts_with("not applied yet: "), "{zone}");
        }
    }

    #[test]
    #[allow(
        clippy::expect_used,
        reason = "a test fails loudly without its temp dir"
    )]
    fn a_zone_is_a_compiled_zone_under_zoneinfo() {
        let d = tempfile::tempdir().expect("tempdir");
        let z = d.path();
        let put = |p: &str, b: &[u8]| {
            let f = z.join(p);
            assert!(std::fs::create_dir_all(f.parent().unwrap_or(z)).is_ok());
            assert!(std::fs::write(f, b).is_ok());
        };
        put("Asia/Tehran", b"TZif2...");
        put("zone.tab", b"# tz zone descriptions\n");
        assert!(!zone_missing(z, "Asia/Tehran"));
        assert!(zone_missing(z, "Asia/Tehrn"));
        assert!(zone_missing(z, "Asia"));
        // A table beside the zones is no zone (as the installer, IL-06).
        assert!(zone_missing(z, "zone.tab"));
        // No zoneinfo here: nothing can be told.
        assert!(!zone_missing(&z.join("none"), "Asia/Tehrn"));
    }

    #[test]
    fn super_or_win_is_told_to_write_mod() {
        // MOD is Super or Alt by keybindings.modifier (audit RC-16).
        for chord in ["SUPER+X", "win+shift+X", "Super+Return"] {
            let e = normalize_chord(chord).err().unwrap_or_default();
            assert!(e.contains("`MOD`"), "{chord}: {e}");
        }
    }

    #[test]
    fn the_plus_key_is_written_plus() {
        // `+` joins the parts, so the key itself is `Plus` (audit RC-16).
        assert_eq!(
            normalize_chord("MOD+Plus").ok(),
            normalize_chord("mod+plus").ok()
        );
        assert!(normalize_chord("MOD+Plus").is_ok());
        for chord in ["MOD++", "MOD+SHIFT++"] {
            let e = normalize_chord(chord).err().unwrap_or_default();
            assert!(e.contains("`Plus`"), "{chord}: {e}");
        }
    }

    #[test]
    fn icon_names() {
        assert!(is_icon_name("git-branch"));
        assert!(!is_icon_name("Git Branch"));
        assert!(!is_icon_name(""));
    }

    #[test]
    fn project_names() {
        assert!(is_project_name("simurvan"));
        assert!(!is_project_name("CallSSH"));
        assert!(!is_project_name("-x"));
        assert!(!is_project_name(""));
        assert!(!is_project_name(&"a".repeat(33)));
    }
}
