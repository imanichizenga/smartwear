# Testing and CI

CI (`.github/workflows/ci.yml`) runs on every push to `main` and on pull requests. Every step is blocking.

| Job | What it runs |
|---|---|
| API | `ruff check`, `manage.py check --deploy`, `makemigrations --check`, `pytest -n 4` (everything except `perf`), then `pytest -m perf -p no:xdist` |
| Packages, admin & web | `pnpm turbo run typecheck lint test`, then production builds of admin and web |
| Flutter | brand-loader check; `roj_flutter` analyze + test; Rider app analyze + tests + screenshots; shopping app analyze + tests; debug APKs |
| Shopping app screenshots | every shot at 360/390 × 1.0/1.3 × light/dark; any overflow fails |

Dependency audits (`pip-audit`, `pnpm audit`) only report: a new upstream advisory shouldn't block unrelated work.

## Rules

- **Lint.** Admin lints with `--max-warnings 0`. Web lints with `--max-warnings 26` (was 37; lower it whenever you fix one): React Compiler advisories
  on older screens, as of 2026-12-11. A new warning fails; lower the number when a screen is cleaned up.
  `flutter analyze --no-fatal-infos` fails on warnings in all three Flutter projects.
- **Performance tests** carry `@pytest.mark.perf`: the search wall-clock budget and the 50-rider socket fan-out.
  They are excluded from the default run, because under `-n 4` timings measure the machine, not the code.
  CI runs them alone (`uv run pytest -m perf -p no:xdist`). The main suite instead checks search's **query count**,
  which is deterministic.
- **OSM map screenshots** (`sim-*-b-osm-track`) paint real OpenStreetMap tiles. They are reported as skipped unless
  `OSM_SHOTS=1`, and run in the manual **OSM screenshots** workflow (Actions → OSM screenshots → Run workflow).
  Locally: `OSM_SHOTS=1 SHOTS=sim- flutter test test/screenshots_test.dart` in `apps/mobile`.
- **Unit tests vs e2e.** Vitest runs `src/**/*.test.ts[x]`. Playwright specs live in `apps/*/e2e`, need the live
  stack (see CONFIGURATION → Simulating a delivery), and run with `npx playwright test <name>`.
