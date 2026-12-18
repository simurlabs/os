# qutebrowser's config, placed by Simurvan (ADR 0237): yours to change.
# Settings made with :set are kept in autoconfig.yml, read first.
config.load_autoconfig()
# The desktop theme's colours, written again when the theme changes.
theme = config.configdir / "simurvan-theme.py"
if theme.exists():
    config.source(str(theme))
