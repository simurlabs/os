# ADR 0232: English accent names

- Status: proposed (2026-12-18)
- Date: 2026-12-18
- Builds on: ADR 0231 (every theme has an English name)
- Changes: the Appearance page's accents (ADR 0195)

## Context

Saman asked for every name on the Appearance page in plain English, so
anyone can say it. ADR 0231 renamed the themes; the accents were still
Sunrise, Anar, Pesteh, Golsorkh and Lajvard, and Sunrise is now also a
theme's name.

## Decision

The accents are Saffron, Teal, Pomegranate, Pistachio, Rose and Lapis,
with the same colours. Their earlier names (sunrise, anar, pesteh,
golsorkh, lajvard) still read from an Appearance choice and from
`simurvan appearance set --accent`, as the accent's name now
(`ACCENT_RENAMED`), so a choice made before keeps its colour.

## Consequences

- No accent shares a name with a theme.
- Tested: every earlier name reads and sets as its name now.
