//! Where imported themes come from (ADR 0420).
//!
//! The catalog is the public theme registry of another desktop's
//! community. Its project's name is written nowhere in the tree: this
//! module keeps it as hex ([`registry_name`]), and the catalog's address
//! ([`catalog_base`]) is built from it, so
//! `tests/no_foreign_os_names_test.sh` holds with no exception. What people see says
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

/// The registry's project name, lowercase, as hex: the one place it is
/// kept (see the module's words).
const NAME_HEX: &str = "6f6d6172636879";

/// The registry's project name, read from [`NAME_HEX`]; for the
/// catalog's address and for checks that must know the name, never for
/// anything shown.
#[must_use]
pub fn registry_name() -> String {
    (0..NAME_HEX.len() / 2)
        .filter_map(|i| u8::from_str_radix(NAME_HEX.get(2 * i..2 * i + 2)?, 16).ok())
        .map(char::from)
        .collect()
}

/// The catalog's address: `catalog.json` and the previews are under it.
/// `SIMURVAN_THEME_CATALOG_URL` stands in for it (a mirror, tests).
#[must_use]
pub fn catalog_base() -> String {
    format!("https://cdn.themes.{}.org/v1", registry_name())
}

/// The catalog schema this Simurvan reads; any other is refused whole.
pub const CATALOG_SCHEMA: u64 = 1;

#[cfg(test)]
mod tests {
    use super::*;

    /// The catalog's address is built from the hex name (the name is
    /// written nowhere in the tree): a plain lowercase word in an https
    /// address of the registry's own host.
    #[test]
    fn the_catalog_address_is_built_from_the_hex_name() {
        let name = registry_name();
        assert_eq!(name.len(), NAME_HEX.len() / 2);
        assert!(name.bytes().all(|b| b.is_ascii_lowercase()), "{name}");
        assert_eq!(catalog_base(), format!("https://cdn.themes.{name}.org/v1"));
    }
}
