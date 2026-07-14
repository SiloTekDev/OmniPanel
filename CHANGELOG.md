# Changelog

All notable changes to the OmniPanel agent are documented in this file.
This project adheres to [Semantic Versioning](https://semver.org/).

## [1.0.1] — 2026-07-14

### Changed
- Generic, game-agnostic positioning across the manifest and docs.
- Manifest now targets `game "common"` so the resource is not tied to a single game.

## [1.0.0] — 2026-07-14

First public release.

### Added
- Read-only telemetry agent for game servers.
- Live players, sessions and map positions.
- Character, economy and inventory synchronisation.
- Connection, transfer (item / money / weapon) and death logging.
- API-key authenticated sync over HTTPS to the OmniPanel service.
- Runtime configuration in `config.lua`, with live module toggles from the panel.
- Tuned for live 150–200 player rosters (staggered reads, batched logs).
