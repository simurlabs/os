# Community themes: how they read in Simurvan

What Simurvan's import (ADR 0420) makes of every theme in the public theme
registry's catalog, by Simurvan's one readability rule (4.5:1 for every
word, docs/THEME-SPEC.md), as the desktop wears a theme (ADR 0399).

Catalog of 2027-01-01 (generated 10:46 +0330, schema 1): 1,191 themes, none
left out by the schema check.

| Mode | Themes | Read as written | Worn lifted | Short |
|---|---:|---:|---:|---:|
| Dark | 1,032 | 172 (16.7%) | 860 (83.3%) | 0 |
| Light | 159 | 6 (3.8%) | 153 (96.2%) | 0 |
| All | 1,191 | 178 (14.9%) | 1,013 (85.1%) | 0 |

- **Read as written**: every pair reads with the theme's colours as its
  author wrote them.
- **Worn lifted**: some pair does not read (most often muted or a bright
  terminal colour on a raised surface); the theme is worn with those
  colours moved in lightness only until every pair reads, hue and
  strength kept, and the worst pair is said once.
- **Short**: some pair would not read even lifted. Eight themes were
  short with their colours as written (a selection the words vanish on,
  or a terminal colour); for those the import grows that colour from the
  seeds instead (`adapt::Written`), and none is short.

Pictures: 3,607 of the catalog's 7,042 stills are JPEG and are kept byte
for byte; the others (PNG, WebP, GIF, SVG) are left out, never converted.
557 themes have no JPEG still.

Made with (a downloaded catalog, never in CI):

```
curl -o catalog.json "$(python3 -c 'import sys; sys.path.insert(0, "tests/ci"); m = __import__("theme-catalog-contract"); print(m.base()[0])')/catalog.json"
SIMURVAN_CATALOG_JSON=catalog.json cargo test --release -p simurvan-theme --test import -- --ignored --nocapture
```

The address is `catalog_base()` in `crates/simurvan-theme/src/import/source.rs`.
