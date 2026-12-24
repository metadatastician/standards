<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
# OpenSSF Best Practices: passing-level draft answers (DRAFT)

Date: 2026-12-05. Status: DRAFT. You submit these on bestpractices.dev; I cannot. No badge is held. Nothing here is pushed.

Evidence was read from shallow clones of `main`:

| Repo | Commit |
|---|---|
| metadatastician/mpsci | d435773 |
| metadatastician/kyq | 5dd95aa |
| hyperpolymath/ijson-jcs | 8a147b3 |
| metadatastician/idris2x | 4ca62b7 |

Criterion names below are from memory of the passing checklist. VERIFY each against the live form before answering. "Met" means I saw file evidence. "Check" means I did not verify it (tags, live site settings, history). "Fix first" means answering Met would be false today.

## Fix before you submit (found while gathering evidence)

1. **ijson-jcs has no LICENSE file.** `Cargo.toml` says MPL-2.0 and the README has a badge, but there is no `LICENSE` or `LICENSES/` folder. `license_location` would fail. Licence edits are owner-only (doctrine 6), so you add it.
2. **ijson-jcs has no SECURITY file, CONTRIBUTING, CODE_OF_CONDUCT or Scorecard workflow.** `report_process`, `vulnerability_report_process`, `contribution` and `contribution_requirements` fail.
3. **ijson-jcs `.github/dependabot.yml` is an unfilled stub** (`package-ecosystem: ""`). It does nothing. Should be `cargo` and `github-actions`.
4. **kyq `.github/SECURITY.md` still points at the template**: advisory link goes to `hyperpolymath/rsr-template-repo`, and the contact is the literal `{{SECURITY_EMAIL}}`. `vulnerability_report_private` would be answered with a wrong link. Fix to `metadatastician/kyq`.
5. kyq has no `CODE_OF_CONDUCT` at repo root (one exists in `.github/`, fine) and no `CHANGELOG`/release-notes file at root. `release_notes` needs a source (GitHub Releases would count; check).
6. mpsci, kyq and idris2x all carry both MPL-2.0 and CC-BY-SA-4.0 texts. The form wants one OSI-approved licence for the code. Answer MPL-2.0 for the software; mention CC-BY-SA-4.0 covers prose (SR-009).

## Answers shared by the three estate-template repos (mpsci, kyq, idris2x)

| Criterion | Draft answer | Evidence |
|---|---|---|
| description_good | Met | `README.adoc` (kyq, mpsci, idris2x) |
| interact | Met | GitHub issues and PRs; `SUPPORT.adoc`/`.github/SUPPORT.md` |
| contribution | Met | `CONTRIBUTING.adoc` (mpsci, idris2x), `CONTRIBUTING.md` (kyq) |
| contribution_requirements | Check | confirm CONTRIBUTING states coding standard and gates; `.github/pull_request_template.md` exists |
| floss_license, floss_license_osi | Met (MPL-2.0) | `LICENSE`, `LICENSES/MPL-2.0.txt` |
| license_location | Met | `LICENSE` at root |
| documentation_basics | Met | README plus `docs/` |
| documentation_interface | Check | per-repo: kyq CLI docs; mpsci Elixir docs; idris2x docs |
| sites_https | Met | github.com only |
| discussion | Met | GitHub issues/PRs (URL-addressable, searchable) |
| english | Met | all docs English |
| maintained | Met | commits on 2026-12-01 to 2026-12-04 |
| repo_public, repo_track, repo_interim, repo_distributed | Met | public GitHub, git, branches |
| version_unique, version_semver, version_tags | Check | tags not fetched in shallow clone. Run `git ls-remote --tags` |
| release_notes, release_notes_vulns | Check | `CHANGELOG.adoc` exists in mpsci and idris2x; kyq needs a source |
| report_url, report_tracker | Met | GitHub issues |
| report_process | Met (mpsci, idris2x); **Fix first (kyq)** | `.github/SECURITY.md`, `CONTRIBUTING` |
| report_responses, enhancement_responses | Check | needs a look at issue history on the live repos |
| report_archive | Met | GitHub keeps issues |
| vulnerability_report_process | Met (mpsci, idris2x); **Fix first (kyq)** | `.github/SECURITY.md` |
| vulnerability_report_private | Met (mpsci, idris2x); **Fix first (kyq)** | GitHub Security Advisories link in SECURITY.md |
| vulnerability_report_response | Met | SECURITY.md promises 48h acknowledgement (criterion needs 14 days) |
| build, build_common_tools, build_floss_tools | Met | Cargo (kyq, idris2x), Mix (mpsci), `Justfile`, `mise.toml` |
| test, test_invocation | Met | `cargo test --locked` / `mix test`; `just test` |
| test_most | Check | no coverage figure seen; say what the suite covers |
| test_continuous_integration | Met | `.github/workflows/rust-ci.yml`, `ci.yml`, `ci-gate.yml` |
| test_policy, tests_are_added, tests_documented_added | Check | confirm `CONTRIBUTING` requires tests |
| warnings, warnings_fixed, warnings_strict | Met (Rust) | `cargo clippy --locked --all-targets -- -D warnings` in `rust-ci.yml`. mpsci is Elixir: Check `mix compile --warnings-as-errors` |
| know_secure_design, know_common_errors | Owner attests | needs a short statement from the primary developer |
| crypto_* | N/A unless the repo implements crypto | kyq/idris2x/mpsci: check; ijson-jcs: N/A (hashing only, no crypto) |
| delivery_mitm | Met | releases via GitHub HTTPS; attestations in `release.yml` |
| delivery_unsigned | Met | no unsigned checksums fetched over HTTP |
| vulnerabilities_fixed_60_days, vulnerabilities_critical_fixed | Check | no known unpatched vulnerabilities; verify GitHub Security tab |
| no_leaked_credentials | Met | `secret-scanner.yml`, `.gitleaksignore` (scanner present; no leak seen) |
| static_analysis, static_analysis_common_vulnerabilities, static_analysis_often | Met | `codeql.yml`, `rust-ci.yml` clippy, `hypatia-scan.yml` |
| static_analysis_fixed | Check | confirm no open medium+ CodeQL alerts |
| dynamic_analysis | Met (kyq `fuzz.yml`, `fuzz/`); Check (mpsci, idris2x) | idris2x has `chaos.yml` |
| dynamic_analysis_unsafe | Check | only if memory-unsafe code exists (Rust `unsafe`, Zig FFI) |
| dynamic_analysis_enable_assertions, dynamic_analysis_fixed | Check | |

## ijson-jcs (hyperpolymath/ijson-jcs)

Same criteria as above, but status differs:

| Criterion | Status | Evidence or gap |
|---|---|---|
| description_good | Met | `README.md` |
| floss_license / license_location | **Fix first** | `Cargo.toml` `license = "MPL-2.0"`; no LICENSE file |
| contribution, contribution_requirements | **Fix first** | no CONTRIBUTING |
| report_process, vulnerability_report_process, vulnerability_report_private | **Fix first** | no SECURITY file |
| documentation_basics, documentation_interface | Met / Check | README, `docs/`, `examples/` |
| build, test, test_invocation | Met | `cargo test --locked --all-features` |
| test_continuous_integration | Met | `.github/workflows/ci.yml`, `rust-ci.yml`, `coverage-gate.yml` |
| test_most | Met (likely) | `tests/` includes conformance and differential tests; `coverage-gate.yml` gives a figure |
| warnings_strict | Met | clippy with `-D warnings` in `ci.yml` |
| static_analysis | Met | clippy; add CodeQL for stronger answer |
| dynamic_analysis | Met | `fuzz/`, `fuzz.yml` |
| release_notes | Met | `CHANGELOG.adoc` |
| delivery_*, signed releases | Fix first (silver) | no release workflow or attestation |
| dependency updates | **Fix first** | broken `dependabot.yml` |

## What you do on the site (per repo)

1. Sign in with GitHub, add the repo, pick the passing level.
2. Answer from the tables above, only after the "Fix first" items are merged.
3. For every "Check", look at the live evidence first; do not answer Met on a guess.
4. Save. The badge shows "in progress" until all must-criteria are Met. Only then does it read passing. Do not add the badge to a README before that.

## Next steps I can take (each needs your go-ahead by selector)

- Draft PRs (SECURITY fix for kyq; LICENSE/SECURITY/CONTRIBUTING/dependabot/Scorecard for ijson-jcs). Licence file content is owner-only, so I would stub nothing for LICENSE and ask you to add it.
- Fetch tags and release history to settle the "Check" rows.
- Add `ijson-jcs` to the plan card for the hub.
