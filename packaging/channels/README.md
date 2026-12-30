# Channel locks (ADR 0013, 0375)

`rc.lock` and `stable.lock` name the exact package files the Release
candidate and Stable channels serve (one SHA-256 per file), the version
(`version=`) and `soak_until`, the time from which they may: the candidate's
cut, or the release. The Promote workflow writes each in a ready pull
request (*candidate* with the version, *release*) and publishes it to its
channel once merged. Procedure:
[docs/RELEASING.md](../../docs/RELEASING.md#release-candidates-and-releases-adr-0013-0375).
No lock means that channel is not served.
