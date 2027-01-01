//! Where imported themes come from (ADR 0420).
//!
//! The catalog is the public theme registry of another desktop's
//! community. It is named in the tree in one line only, the address below,
//! which something reads verbatim; `tests/no_foreign_os_names_test.sh`
//! allows that line of this file and nothing else. What people see says
//! what the themes are and where they came from without any name that
//! could read as affiliation or endorsement: [`LABEL`] over the section,
//! [`SOURCE`] under each theme, and each theme's own author, repository
//! and licence.

/// The label over imported themes: the switcher's own section after
/// Simurvan's themes, and the menu's catalog.
pub const LABEL: &str = "Community themes";

/// The small, factual line under each imported theme: where it came from.
pub const SOURCE: &str = "From the public theme registry";

/// What is shown for a theme whose repository states no licence.
pub const NO_LICENCE: &str = "No licence stated";

/// The catalog's address: `catalog.json` and the previews are under it.
/// `SIMURVAN_THEME_CATALOG_URL` stands in for it (a mirror, tests).
pub const CATALOG_BASE: &str = "https://cdn.themes.omarchy.org/v1";

/// The catalog schema this Simurvan reads; any other is refused whole.
pub const CATALOG_SCHEMA: u64 = 1;
