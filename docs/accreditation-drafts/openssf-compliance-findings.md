<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
# Why `openssf-compliance` fails on the four mint PRs (2026-12-05)

Method: read-only. I cloned each repo, fetched the PR head (`pull/N/head`) and ran the repo's own `scripts/check-no-placeholders.sh` (the last step of the `openssf-compliance` job). I did not read the CI logs themselves: this session has no API access to those repos. So this is a local reproduction, not the CI log. Please compare with the log.

## Result

| PR | Head | Files with unfilled `{{TOKEN}}` | Other steps (SECURITY, LICENSE, CONTRIBUTING, README, CHANGELOG, .machine_readable) |
|---|---|---|---|
| first-post #37 | 2d6ffa6 | 47 | files present (`.github/CONTRIBUTING.md` found) |
| Git-Estate-Logistics-Office #5 | c6443c8 | 69 | files present |
| subsystem-warrior #11 | 89fd906 | 66 | files present |
| odraz #26 | 022deb0 | 67 | files present |

Cause: the last step fails. Each PR head still holds many unfilled tokens, so the mint has not run `just repo-init` to completion (or the PRs fill only some tokens). The check is correct; the repos are still template instantiations.

The only failing step I reproduce is the token check. The other file-presence steps look satisfied in all four.

## Tokens only you can supply (cannot be derived)

| Token | Meaning | Appears in |
|---|---|---|
| `AUTHOR` | Legal name for copyright | all four |
| `AUTHOR_EMAIL` | Contact email | all four |
| `AUTHOR_FIRST`, `AUTHOR_LAST`, `AUTHOR_INITIALS` | Citation name parts | all four |
| `AUTHOR_ORCID` | ORCID iD (blank drops the line) | GELO, subsystem-warrior |
| `AUTHOR_ORG` | Affiliation | all four |
| `SECURITY_EMAIL` | Security contact | GELO, subsystem-warrior, odraz (first-post already filled) |
| `CONDUCT_EMAIL`, `CONDUCT_TEAM`, `RESPONSE_TIME` | Code of conduct contact | first-post (team, time), subsystem-warrior, odraz |
| `PROJECT_NAME`, `PROJECT_DESCRIPTION` | Human name, one line | all |
| `PROJECT_DOMAIN`, `PROJECT_KIND`, `PROJECT_UNIQUE_STRENGTH` | Anchor and methodology text | all |
| `OPENSSF_BP_ID` / `OPENSSF_PROJECT_ID` | Best Practices project number (you get this when you register on bestpractices.dev) | first-post, GELO, subsystem-warrior |
| `LANG_STACK`, `BUILD_CMD`, `TEST_CMD`, `BUILD_OUTPUT_PATH`, `DEPS`, `MUST_INVARIANTS`, `PACKAGE_NAME` | Build facts for each repo | all |
| `PORT`, `REGISTRY` | Container settings. If the repo ships no container, the whole `container/` tree could go instead | all |
| `PACKAGE_UUID` | Julia only. Drop the Julia archetype if unused | GELO, subsystem-warrior, odraz |

## Licence tokens specifically

- `{{LICENSE}}` is the only licence token. It sits in `container/Containerfile` and `container/stapeln/manifest.toml` (and `build/container/...` in GELO, subsystem-warrior, odraz). Value: the SPDX id, which the repos' `LICENSE` and `LICENSES/` imply is `MPL-2.0`. The owner still confirms it (licence edits are owner-only).
- `LICENSE` and `LICENSES/` are present in all four PR heads, so the licence-file step passes.
- first-post carries `AGPL-3.0-or-later` as well as MPL-2.0 and CC-BY-SA-4.0. Owner to confirm that is intended.
- Open conflict with SR-009's dual SPDX line (`MPL-2.0 AND CC-BY-SA-4.0`) is unchanged and is not touched here.

## Derivable (no owner input needed)

`OWNER` = metadatastician (check per repo), `REPO` = slug, `FORGE` = github.com, `CURRENT_YEAR` = 2026, `CURRENT_DATE`, `UUID` = generated.

## Not done / next

- Nothing pushed. Filling tokens is a sweep across about 50-70 files per repo, and touches licence-bearing headers, so I am not doing it without your go-ahead.
- Cheapest route: run the repos' own `just repo-init` with your answers, or answer the token list once and I fill all four in draft PRs against the mint branches.
- Scorecard: all four already have `.github/workflows/scorecard.yml`. README badge: present in GELO and subsystem-warrior (grep count 1), absent in first-post and odraz. A badge-only PR for those two is the small gap. I have not read the workflows' content yet.
