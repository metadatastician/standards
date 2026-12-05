<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
# SLSA, REUSE and SBOM gap list: four priority repos (DRAFT, 2026-12-05)

Status: draft. Evidence is from a grep of `main` in each clone (workflow names, files). It shows what exists, not whether it works. I have not run any workflow or REUSE lint. No badge, level or certificate is held.

| Repo | Licence files | REUSE config | SPDX id in source | SBOM | Provenance | Signing |
|---|---|---|---|---|---|---|
| mpsci | LICENSE, LICENSES/{MPL-2.0, CC-BY-SA-4.0} | `.machine_readable/compliance/reuse/dep5` (non-standard path) | 97 of 97 source files | none | `release.yml` | `release.yml` mentions cosign/sigstore |
| kyq | LICENSE, LICENSES/{MPL-2.0, CC-BY-SA-4.0} | none | 8 of 8 | none | `release.yml` | none seen |
| ijson-jcs | **none** | none | 12 of 12 | none | **no release workflow** | none |
| idris2x | LICENSE, LICENSES/{MPL-2.0, CC-BY-SA-4.0} | `.machine_readable/compliance/reuse/dep5` (non-standard path) | 13 of 13 | none | `release.yml`, `factory.yml` | none seen |

Only counted `src/` and `lib/` source files. Docs, config and data files were not checked, and REUSE needs every file covered.

## REUSE / SPDX

Gaps, all four:
1. No REUSE lint in CI (no `reuse lint` workflow anywhere). Add the `fsfe/reuse-action`, pinned by SHA.
2. REUSE reads `REUSE.toml` or `.reuse/dep5`. mpsci and idris2x keep dep5 under `.machine_readable/compliance/reuse/`, where the tool will not find it. kyq and ijson-jcs have none. The tool would report the non-source files as uncovered.
3. ijson-jcs has no licence texts at all (owner-only; already flagged in PR #65).
4. The dep5 files in the template repos still hold `{{...}}` tokens (seen in the four mint repos; I did not check these four).
5. Licence policy: files that are code get MPL-2.0; prose gets CC-BY-SA-4.0. SR-009 says new files get a dual first line `MPL-2.0 AND CC-BY-SA-4.0` and conflicts with that policy. REUSE lint will pass either way, but the owner should settle which is right before a sweep. No header sweep is proposed.

## SBOM

Gap, all four: nothing generates an SBOM. Proposal:
- Per release, generate CycloneDX (JSON) with `cargo-cyclonedx` (kyq, idris2x, ijson-jcs) or the Elixir `mix sbom.cyclonedx` (mpsci), attach to the GitHub release, and attest it.
- Put this in one reusable workflow in `metadatastician/standards` and call it from each repo's `release.yml`.
- VEX only if a known CVE appears.
- The CRA needs an SBOM per product anyway, so this is not wasted work.

## SLSA

Evidence: `release.yml` in mpsci, kyq and idris2x uses `attest-build-provenance` (GitHub artifact attestations). That is the route to SLSA Build L2 when the build runs on a GitHub-hosted runner and the attestation covers the released artifact. Not yet verified for each repo:
- Do the attested subjects match the released files?
- Do releases exist as signed tags at all? (Tags not fetched; I did not check.)
- Is the workflow reusable and isolated enough for L3? Probably not today; L3 needs the build to run in a reusable workflow the caller cannot tamper with, plus protected branches.

Per repo:
- mpsci: closest. Attestation plus cosign present. Check what is signed. Add SBOM and REUSE lint.
- kyq: attestation present, no signing. Add SBOM; decide on cosign.
- idris2x: attestation in two workflows. Add SBOM and REUSE. Check whether `factory.yml` is a release path.
- ijson-jcs: nothing. A library on crates.io or GitHub needs a `release.yml` first (build, attest, SBOM). Not worth building until LICENSE exists.

Claim wording until verified: "builds use GitHub artifact attestations". Do not say "SLSA L2" until a release has been verified with `gh attestation verify` and the owner approves the wording.

## Supply-chain hygiene seen (relevant to Scorecard)

- Workflow `uses:` lines are mostly pinned by SHA in all four repos (counts: mpsci 94, kyq 23, idris2x 102, ijson-jcs 11 SHA-pinned). I did not count the unpinned ones, so I cannot say "all".
- Dependabot: fixed for ijson-jcs in PR #65. The cargo entries for `fuzz/` and `verification/creusot/` are still unpushed (see below).

## Proposed order (each as a draft PR; every push needs your selector confirmation)

1. `standards`: reusable `reuse-lint.yml` and `sbom.yml` (one place, pinned).
2. Each repo: a short caller workflow, plus move or copy the dep5 to a place REUSE reads. Check first that the lint passes.
3. ijson-jcs: after you add LICENSE.
4. Verify one real attestation per repo with `gh attestation verify`. Then (and only then) the wording question.

## Open items

- ijson-jcs#65 follow-up commit f71ca56 is unpushed (repo rules rejected the push).
- Checked `metadatastician/standards/.github/workflows/`: it has `scorecard-reusable.yml`, `scorecard.yml` and `scorecard-enforcer.yml`, but no REUSE, SBOM, SLSA or release workflow. So step 1 above (new reusable `reuse-lint.yml` and `sbom.yml`) is real new work. I have not read what `scorecard-reusable.yml` accepts.
