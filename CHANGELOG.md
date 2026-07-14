# Changelog

All notable changes to the OmniPanel agent are documented in this file.
This project adheres to [Semantic Versioning](https://semver.org/).

## [1.0.2] — 2026-07-14

### Changed
- Documentation now states platform/framework compatibility clearly
  (RedM / VORP) so it is obvious where the free agent runs.
- Manifest targets `game "rdr3"` again (suppresses the RedM prerelease warning).
- Added a note that this project is not affiliated with or endorsed by Cfx.re,
  Rockstar Games or Take-Two.

## [1.0.1] — 2026-07-14

### Changed
- Adjusted positioning wording (superseded by 1.0.2).

## [1.0.0] — 2026-07-14

First public release.

### Added
- Read-only telemetry agent for RedM / VORP servers.
- Live players, sessions and map positions.
- Character, economy and inventory synchronisation.
- Connection, transfer (item / money / weapon) and death logging.
- API-key authenticated sync over HTTPS to the OmniPanel service.
- Runtime configuration in `config.lua`, with live module toggles from the panel.
- Tuned for live 150–200 player rosters (staggered reads, batched logs).
