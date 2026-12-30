use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;

/// The whole machine, as described by `system.toml`.
///
/// Every section has defaults, so an empty file containing only
/// `schema_version = 1` is a valid config.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SystemConfig {
    /// Must equal [`crate::SCHEMA_VERSION`]. Required so that future
    /// migrations always know what they are reading.
    pub schema_version: u32,
    #[serde(default)]
    pub system: System,
    #[serde(default)]
    pub appearance: Appearance,
    #[serde(default)]
    pub theme: ThemeSettings,
    #[serde(default)]
    pub keybindings: Keybindings,
    #[serde(default)]
    pub apps: Apps,
    #[serde(default)]
    pub update: Update,
    #[serde(default, rename = "project")]
    pub projects: Vec<Project>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct System {
    /// IANA zone, e.g. `Asia/Tehran`. `None` leaves the system setting alone.
    pub timezone: Option<String>,
    pub locale: String,
    /// XKB layouts in switch order, e.g. `["us", "ir"]`.
    pub keyboard_layouts: Vec<String>,
}

impl Default for System {
    fn default() -> Self {
        Self {
            timezone: None,
            locale: "en_US.UTF-8".into(),
            keyboard_layouts: vec!["us".into()],
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Appearance {
    pub theme: String,
    pub font: String,
    pub font_size: u8,
    pub gaps: u8,
    /// No motion in the login screen, the shell and the desktop
    /// (`SIMURVAN_REDUCED_MOTION=1`, ADR 0135). The login screen, where no
    /// one is logged in yet, reads the machine's `/etc/simurvan/system.toml`.
    pub reduced_motion: bool,
}

impl Default for Appearance {
    fn default() -> Self {
        Self {
            theme: "sunset".into(),
            font: "JetBrains Mono".into(),
            font_size: 11,
            gaps: 6,
            reduced_motion: false,
        }
    }
}

/// How a theme of one's own that does not read is worn (ADR 0381).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct ThemeSettings {
    /// `false` (the default): a theme of one's own that fails `simurvan
    /// theme check` is worn as its author wrote it, with a notice naming
    /// its worst pair. `true`: it is not worn; the built-in theme of its
    /// name is, or system.toml's theme when it has none.
    pub strict: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Modifier {
    Super,
    Alt,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Keybindings {
    /// The OS modifier. All built-in bindings are expressed relative to it.
    pub modifier: Modifier,
    /// Action id -> chord, e.g. `"palette.open" = "MOD+Space"`. Only actions
    /// the user wants to change need to be listed.
    pub overrides: BTreeMap<String, String>,
}

impl Default for Keybindings {
    fn default() -> Self {
        Self {
            modifier: Modifier::Super,
            overrides: BTreeMap::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Apps {
    pub terminal: String,
    pub editor: String,
    pub browser: String,
}

impl Default for Apps {
    fn default() -> Self {
        Self {
            terminal: "foot".into(),
            editor: "nvim".into(),
            browser: "chromium".into(),
        }
    }
}

/// The update channel (ADR 0374). Chosen in the menu's Channel page or
/// with `simurvan channel set`; `testing` and the old `nightly` read as
/// Edge, the release every merge reaches.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Channel {
    Stable,
    Rc,
    #[serde(alias = "testing", alias = "nightly")]
    Edge,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, default)]
pub struct Update {
    pub channel: Channel,
    /// Take a btrfs snapshot before every update. Turning this off is allowed
    /// but produces a warning: it removes the rollback guarantee.
    pub snapshot_before_update: bool,
    /// How many updates keep their snapshots (a pre and a post each, with
    /// the other pairs simurvan took before them); older ones are deleted
    /// after an update is kept. snapper's own limits are left to the admin
    /// (ADR 0103).
    pub keep_snapshots: u32,
}

impl Default for Update {
    fn default() -> Self {
        Self {
            channel: Channel::Stable,
            snapshot_before_update: true,
            keep_snapshots: 10,
        }
    }
}

/// A project workspace (phase 4). Declared now so the schema is stable.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Project {
    /// Short id used in commands and keybindings: `[a-z0-9-]`, 1..=32 chars.
    pub name: String,
    pub path: PathBuf,
    /// Commands started in terminal tabs when the project opens.
    #[serde(default)]
    pub terminals: Vec<String>,
    #[serde(default)]
    pub open_editor: bool,
    /// Browser profile name; `None` means the default profile.
    #[serde(default)]
    pub browser_profile: Option<String>,
    /// Icon name from the system icon set (`[a-z0-9-]`), shown in the
    /// Project Rail. `None` shows the project's initial.
    #[serde(default)]
    pub icon: Option<String>,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn example() -> SystemConfig {
        SystemConfig::from_toml_str(crate::EXAMPLE).unwrap_or_else(|_| SystemConfig {
            schema_version: 0,
            system: System {
                timezone: Some("unparsable example".into()),
                ..System::default()
            },
            appearance: Appearance::default(),
            theme: ThemeSettings::default(),
            keybindings: Keybindings::default(),
            apps: Apps::default(),
            update: Update::default(),
            projects: Vec::new(),
        })
    }

    /// The family the shipped fontconfig prefers for `monospace`.
    fn shipped_mono() -> Option<String> {
        let conf = include_str!("../../../system/etc/fonts/local.conf");
        let alias = conf
            .lines()
            .find(|l| l.contains("<family>monospace</family>"))?;
        let prefer = alias.split("<prefer>").nth(1)?;
        let first = prefer.strip_prefix("<family>")?;
        Some(first.split('<').next()?.to_owned())
    }

    #[test]
    fn the_example_keeps_the_system_defaults() {
        // `config init` writes the example as each person's system.toml
        // (setup-user): no zone set for them, and US English alone, as the
        // desktop's defaults (ADR 0078 decision 3; audit UI-18).
        let c = example();
        assert_eq!(c.schema_version, crate::SCHEMA_VERSION);
        assert_eq!(c.system, System::default());
    }

    #[test]
    fn the_font_is_the_one_simurvan_ships() {
        // ttf-jetbrains-mono's family, as fontconfig and foot name it
        // (audit UI-18), in the default and in the example.
        let mono = shipped_mono();
        assert_eq!(mono.as_deref(), Some("JetBrains Mono"));
        // Simurvan's foot look, which the person's foot.ini includes (ADR 0219).
        let foot = include_str!("../../../system/usr/share/simurvan/foot/foot.ini");
        assert!(
            foot.lines()
                .any(|l| l.starts_with(&format!("font={}:", mono.as_deref().unwrap_or("?")))),
            "foot.ini names another font"
        );
        assert_eq!(Some(Appearance::default().font), mono);
        assert_eq!(example().appearance.font, Appearance::default().font);
    }

    #[test]
    fn reduced_motion_is_off_unless_asked_for() {
        // Audit UI-6, ADR 0135: off by default and in the example, which
        // names the key so it can be found; on when a file says so.
        assert!(!Appearance::default().reduced_motion);
        assert!(!example().appearance.reduced_motion);
        assert!(
            crate::EXAMPLE
                .lines()
                .any(|l| l.starts_with("reduced_motion = false"))
        );
        let on = SystemConfig::from_toml_str(
            "schema_version = 1\n[appearance]\nreduced_motion = true\n",
        )
        .map(|c| c.appearance.reduced_motion);
        assert_eq!(on.ok(), Some(true));
    }

    #[test]
    fn a_theme_is_worn_with_a_notice_unless_strict() {
        // ADR 0381: off by default and in the example, which names it.
        assert!(!ThemeSettings::default().strict);
        assert!(!example().theme.strict);
        assert!(
            crate::EXAMPLE
                .lines()
                .any(|l| l.starts_with("strict = false"))
        );
        let on = SystemConfig::from_toml_str("schema_version = 1\n[theme]\nstrict = true\n")
            .map(|c| c.theme.strict);
        assert_eq!(on.ok(), Some(true));
        assert!(
            SystemConfig::from_toml_str("schema_version = 1\n[theme]\nstrictly = true\n").is_err()
        );
    }
}
