# The stable lock (ADR 0013, 0374, 0383)

`stable.lock` names the exact package files the Stable channel serves (one
SHA-256 per file), the version (`version=`) and `soak_until`, the time from
which it may: the release. The Promote workflow's *release* writes it from
the files Release candidate serves, in a ready pull request, and publishes
it to stable once merged. Release candidate has no lock: it is every green
push to the newest `release/X.Y` branch. Procedure:
[docs/RELEASING.md](../../docs/RELEASING.md#release-candidates-and-releases-adr-0013-0374-0383).
No lock means stable is not served.
