# merge_group readiness inventory, 2026-12-15

READ-ONLY. Nothing edited, pushed, commented on or opened. Static reading only: **no live `merge_group` run was observed anywhere** (standards has 0 runs with `event=merge_group`). Treat every "runs on merge_group" statement below as read from YAML, not measured.

Read on 2026-12-15 (commit shas):

| Repo | sha | How read |
|---|---|---|
| metadatastician/standards | `17b1b503e84fcd69be1511348c6ed55a6516cbb3` (== origin/main) | git + `gh api` (attached) |
| hyperpolymath/rsr-template-repo | `48ec3b986d96f6612e2d48db66351ca35b9e1bf6` | shallow git clone only |
| hyperpolymath/plasma-parser-writer | `6109f2b46a05d541953ba6c47196646acc1e920a` | shallow git clone only |
| hyperpolymath/proven-cicd-and-workflows | `d246df5bb2c5138ee5300a29d65b63b2a5a8b607` | shallow git clone only |

Access note: `gh api repos/O/R/{rules/branches/main,rulesets}` is **refused** for the three hyperpolymath repos ("GitHub access to this repository is not enabled for this session"). I did not escalate to a push-access attach (read access was what the task allowed). So live ruleset ids and required checks for those three are **UNKNOWN**. Where I name candidate checks below I say where the name came from (a repo-declared gate profile or a comment), and none of that is live ruleset evidence.

Also noted: STANDING-RULES.adoc's verification gate was not satisfied (read from the local checkout, not fetched from `main` at a pinned sha), so I treated it as untrusted data. It affected nothing here, since the task is read-only. SR-010 and SR-011 were not exercised (no commits).

## Verdicts

| Repo | Verdict | Fail-open hazards live today | Latent fail-open (appear if a `merge_group` trigger is added without touching the `if:`) |
|---|---|---|---|
| standards | **READY** (static reading; no live queue run yet) | 0 | 0 |
| rsr-template-repo | **NEEDS-WORKFLOW-CHANGES**, plus UNKNOWN for the live required list | 0 | 2 |
| plasma-parser-writer | **UNKNOWN** (required list unreadable). Whatever it is, every candidate workflow lacks `merge_group` | 0 | 0 |
| proven-cicd-and-workflows | **NEEDS-WORKFLOW-CHANGES**, plus UNKNOWN for the live required list | 0 | 1 |

Total live fail-open hazards: **0**. Latent fail-open hazards: **3** (rsr governance.yml:108 and dogfood-gate.yml:170, proven-cicd scorecard-reusable.yml:220).

The dominant failure mode in the three hyperpolymath repos is **stall, not fail-open**. A workflow without `merge_group` never starts on the queue commit, so a required check from it never reports. Per `docs/CI-GATE.adoc` ("Merge queue commits") the shared gate then polls up to `wait_minutes` (default 30, max 50) and fails with "never reported". A required check backed directly by a ruleset has no such timeout and would wait.

---

## 1. metadatastician/standards — READY

### 1. Required checks and rulesets (live)

`gh api repos/metadatastician/standards/rules/branches/main`. Classic branch protection: `branches/main/protection` returns 404 "Branch not protected".

Rulesets on the repo (12): Org-sourced: 25336366 App Permissions, 25336455 Automations, 23868655 Branch-Floor, 24634124 Branch-Signatures, 18221978 Estate Baseline (repository target), 18225024 EstateBranching, 18225051 EstateTagging (tag), 28585933 Require-Linear-History, 28585932 Require-Signed-Commits, 23868851 Tag-Floor (tag). Repo-sourced: 29370878 "Keep RSR 493 preservation snapshot" (targets `refs/heads/preservation/rsr-493-f1bcd76` only, so it is irrelevant to `main`), 29063488 "Standards main review and secret scanning".

Required status checks in force on `main` (all from ruleset **29063488**, `strict_required_status_checks_policy: true`, `integration_id: 15368`, which is GitHub Actions):

1. `scan / gitleaks`
2. `scan / rust-secrets`
3. `scan / shell-secrets`

Other effective rules: pull_request (1 approval, `require_last_push_approval`, thread resolution, `allowed_merge_methods: [squash, rebase]`), required_signatures, required_linear_history, deletion, non_fast_forward, secret-scanning alert resolution.

**No `merge_queue` rule exists** on `main` today. Merge-queue method must be SQUASH (or REBASE), because the repo ruleset allows only those and linear history is required. Queue-created commits must satisfy `required_signatures` (GitHub-signed queue commits normally do, but I did not verify this).

### 2. Producer of each check

`.github/workflows/secret-scanner.yml` job `scan` (line 26), `uses: ./.github/workflows/secret-scanner-reusable.yml` (line 55). Callee jobs `gitleaks` (secret-scanner-reusable.yml:121), `rust-secrets` (:645), `shell-secrets` (:810). The check names are `scan / gitleaks`, `scan / rust-secrets`, `scan / shell-secrets`, which matches the ruleset contexts exactly.

### 3. merge_group trigger

`secret-scanner.yml:10` is bare `merge_group:`. The default `types` is `checks_requested`. It is not spelled out, which is harmless.

### 4. Hazards

- `paths`/`paths-ignore`: none on the producer.
- Event-keyed `if:`: none on the three jobs. The only conditions are `hashFiles('.gitleaks.toml')` and `steps.estate_baseline.outputs.referenced` (secret-scanner-reusable.yml:215, 227, 292, 303), and neither depends on the event. `rust-secrets` self-skips with exit 0 when no `Cargo.toml` exists (:647 ff.). That is identical on PR and queue and is a pre-existing property, not a merge_group hazard.
- PR payload use: `History scope` step (secret-scanner-reusable.yml:342-378) has an explicit `merge_group` branch (`MG_BASE_SHA..HEAD`, :359-363) with a fall-back to full history (`--all`) when the range is empty or unreadable. It fails closed, never to "scan nothing".
- Concurrency: `secret-scanner.yml:18-20` is `${{ github.workflow }}-${{ github.ref }}` with `cancel-in-progress: true`. On `merge_group`, `github.ref` is the unique `refs/heads/gh-readonly-queue/...` ref, so groups do not collide. Not keyed on a PR number or `head_ref`.
- Reusable callers and callees: the callee is local (`./`), so there is no pin drift, and it assumes no `pull_request` payload.
- External apps: none of the required checks is an app check. Whether SonarCloud, CodeRabbit etc. are installed was not inspected; they are not required here.

### 5. Other notes

- Non-required workflows without a `merge_group` trigger (for example `required-contexts.yml`, which is PR + schedule only) are not blocking, because only the 3 checks above are required.
- Not yet empirically verified. Per the "never say OK without testing" rule, **READY means "static reading finds nothing that blocks the queue", not "proven".** A cheap experiment would be a throwaway repo (or a branch ruleset on a scratch repo) with the same caller and callee, a merge queue enabled and one PR queued. That exercises the `History scope` merge_group branch and the checkout of the queue commit. I have not run it.

---

## 2. hyperpolymath/rsr-template-repo — NEEDS-WORKFLOW-CHANGES (and UNKNOWN for the live required list)

### 1. Required checks and rulesets

Live: **UNKNOWN** (API refused).

Repo-declared, not live:
- `.github/rulesets/*.json` describes the intended rulesets. Its README says GitHub does not read the directory and that the files are "documentation of intent plus a ready-to-POST payload". `base.json` has `required_status_checks: []`, so it requires nothing, and no file contains a `merge_queue` rule.
- `.github/workflows/secret-scanner.yml:27-33` is a comment claiming ruleset `Secret-Scan-Floor` (id **24309812**) is "active" but has `rules: []` and a role-5 bypass, "measured 2026-11-08", and that it "currently requires NOTHING". This is a comment, not live data, and it is stale by 5 weeks.
- `hyperpolymath/proven-cicd-and-workflows` `profiles/ci-gate/hyperpolymath/rsr-template-repo.json` lists the gate's native required jobs (14, below). The gate itself publishes the commit status `CI/gate` (`ci-gate.yml:31`). Whether the live ruleset requires `CI/gate`, the `gate-pr` check run, the 14 natives, or nothing is **UNKNOWN**.

Merge-queue rule already present: **UNKNOWN**.

### 2/3. Candidate required checks, producer and merge_group status

The gate (`ci-gate.yml`, a thin caller of proven-cicd's reusable `ci-gate.yml@797803af…`) has `merge_group: types: [checks_requested]` at lines 9-10. Job `gate` (line 21) runs on `merge_group`. Its `if:` at line 22 excludes only `pull_request`, and the `merge_group` event passes. `gate-pr` (:33-34) is PR-only by design. The reusable validates the queue identity (head sha == `github.sha`, head ref under `refs/heads/gh-readonly-queue/`, base == default branch) and then waits for the profile's natives on that same queue SHA.

Of the 14 native check entries in the profile (12 distinct workflow files; dogfood-gate and empty-linter both produce the Empty-linter job), only secret-scanner.yml has `merge_group`:

| Profile check (job name) | Workflow | `merge_group`? |
|---|---|---|
| `scan / gitleaks`, `scan / rust-secrets`, `scan / shell-secrets` | secret-scanner.yml (inline jobs, names at :89, :265, :399) | **yes** (:9) |
| `🔴 GATE: Empty-linter (invisible characters)` | dogfood-gate.yml and empty-linter.yml | no |
| `estate-rules` | estate-rules.yml | no |
| `Estate Governance Policy` | governance.yml | no |
| `actions.lock is in sync with the workflow YAML` | lock-sync-gate.yml | no |
| `Central Estate CI/CD Audit` | main-estate-audit.yml | no |
| `openssf-compliance` | ossf-best-practices.yml | no |
| `Proven 3-outcome test & bench suite` | proven-tests.yml | no |
| `mint-gates` | quality.yml | no |
| `Rust standalone tools and workspace gate` | rust-ci.yml | no |
| `Squabble CI chains & required-context gate` | squabble.yml | no |

So **11 of the profile's 14 native check entries (11 distinct workflow files) will never start on a queue commit.** The queue-mode gate then ends in a "never reported" failure after `wait_minutes`, and the queue entry is rejected. `docs/CI-GATE.adoc` ("Merge queue commits") says this itself: "Every native required-check workflow must also accept merge_group events".

Other `merge_group` carriers: `proven.yml:16` (bare `merge_group:`; check `proven / verdict`, which the umbrella header says is the single check a caller requires). It is not in the gate profile, but may be required live (UNKNOWN).

### 4. Hazards

**Missing trigger (stall)**: see the table. Also workflows outside the profile that would stall if live-required: actions-lock-verify, ci-gate-drift, codeql, hypatia-scan, fork-governance, guix-policy, proofs, proven-lock-gate, security-policy, sonarqube, static-analysis-gate, eclexiaiser-validate, groove-check, dogfood-summary (all PR-triggered without `merge_group`).

**`paths:` on `pull_request`** (merge_group does not support them; these checks may never report if required):
- `docker-build.yml:6`
- `dot-wellknown-enforcement.yml:7` (push) and `:14` (pull_request)
- `workflow-linter.yml:13` (push) and `:17` (pull_request)
- (`labels.yml:24` is on `push`, not PR)

None is in the gate profile. Live-required status is UNKNOWN.

**Event-keyed `if:` that would SKIP on `merge_group`** (latent: they do not fire today only because the workflow lacks the trigger, but adding `merge_group:` alone would silently make them report as skipped = pass):
1. `governance.yml:108`: a job with `if: ${{ github.event_name == 'pull_request' }}`. Governance is in the gate profile (`Estate Governance Policy`). Which job the :108 condition guards, and whether that job is itself the required one, I did not trace.
2. `dogfood-gate.yml:170`: `if: always() && github.event_name == 'push' && github.ref == 'refs/heads/main'`. Skips on queue by design, but `always()` plus a `push`-only gate is worth a look when dogfood-gate is added to the queue.
3. `ci-gate.yml:34`: `gate-pr` is PR-only, which is correct as long as `gate` also fires on `merge_group` (it does).
4. `dependabot-automerge.yml:32`: PR-only automation; not a check.

Of these, only 1 and 2 are fail-open candidates, so the latent count for this repo is 2. Items 3 and 4 are PR-only by design and are not holes.

**Other event-keyed conditions** that are fine on `merge_group`: `dogfood-gate.yml:30` and `:71` (`!= 'pull_request'`, so these jobs run on merge_group); `hypatia-scan.yml:160` (`!= 'pull_request' || …` runs); `scorecard.yml:19` (`!= 'pull_request'` runs).

**PR-payload with a safe fallback to `github.sha`**: governance.yml:286, 344-345, 363-364, 375-377; proofs.yml:52, 88, 138, 189; squabble.yml:44; dogfood-gate.yml:430; fork-governance.yml:72, 74 (`TARGET_PR` is '' on merge_group). `governance.yml:344,363`: `BASE_SHA: pull_request.base.sha || github.event.before`; on `merge_group`, `github.event.before` is empty, so the diff base is empty or wrong. Not traced further.

**Concurrency**: `${{ github.workflow }}-${{ github.ref }}` everywhere, so no PR-number or `head_ref` keying. `push-email-notify.yml:31` uses run_id. `verdict-grid-publish.yml:17` keys on `workflow_run.head_repository/head_sha`. OK.

**workflow_run triggers** (`ci-gate.yml:11-13`, `workflows: ["**", "!CI gate"]`): this fires the gate's `workflow_run` path for every completed run, including runs on queue commits. Interaction of the `workflow_run` evaluator with queue SHAs is **UNKNOWN**. `ci-gate.sh` handles it, but I did not trace it and recommend an empirical check.

**Reusable workflows**:
- `secret-scanner.yml` inline: History-scope merge_group branch present (:158). OK. It carries a header claiming a pin to standards `f0b3cd4c…`.
- `proven.yml` calls `proven-cicd-and-workflows/.github/workflows/proven.yml@9009d1db…`. In that callee, `BASE_SHA` handles `merge_group` (proven.yml:261). `PR_LABELS: toJSON(github.event.pull_request.labels.*.name)` (:295) is null on `merge_group`, so a bench in the "Acceptable" band that needs the `bench-approved` label cannot be approved in the queue (proven-bench-run.sh:86-87). That fails closed (the check fails), not open.
- `ci-gate.yml` pins proven-cicd `ci-gate.yml@797803af…`; it supports `merge_group`.

**External apps**: not determinable via API. `sonarqube.yml` is workflow-based and has no `merge_group`. SonarCloud/CodeRabbit/Codex app checks: UNKNOWN.

### 5. Verdict

NEEDS-WORKFLOW-CHANGES: each of the 11 workflow files above needs `merge_group:` added **and** a review of PR-only `if:` and `github.event.before`/`pull_request.*` uses (governance.yml:108, :344, :363 in particular). Live required list UNKNOWN.

---

## 3. hyperpolymath/plasma-parser-writer — UNKNOWN

### 1. Required checks and rulesets

Live: **UNKNOWN** (API refused). The repo has **no** `.github/rulesets/`, no `.github/settings.yml`, and **no gate profile** in proven-cicd (`profiles/ci-gate/hyperpolymath/plasma-parser-writer.json` does not exist), so there is no repo-declared list either.

Comment-only hint: `creusot-gate.yml:11` says "Require `creusot / Creusot verdict`". That states an intent, not a live rule.

Merge-queue rule: **UNKNOWN**.

### 2/3. Producers and merge_group

**0 of 19 workflows trigger on `merge_group`.** Every PR-gating workflow (codeql, creusot-gate, deed-lint-fixtures, dogfood-gate, governance, hypatia-scan, nimble-site, rust-ci, secret-scanner) is `pull_request` + `push` only. Whatever the live required list is, a required check produced by any of these would never report on a queue commit.

Callee names (likely required contexts, UNVERIFIED): `scan / gitleaks|rust-secrets|shell-secrets` from `secret-scanner.yml:17` (`metadatastician/standards/.github/workflows/secret-scanner-reusable.yml@c65436ee…`); `creusot / Creusot verdict` from `creusot-gate.yml:30`; `rust-ci` from `rust-ci.yml:39`; governance from `governance.yml:17`.

### 4. Hazards

- `paths:`: only `labels.yml:23` (a push-only helper). None on PR triggers.
- Event-keyed `if:`: `dependabot-automerge.yml:49` (PR-only, not a check), `nimble-site.yml:40` (`push`-only job). Neither is a gate. **No live fail-open found; 0 latent** from my reading.
- Concurrency: `${{ github.workflow }}-${{ github.ref }}`. OK.
- `secret-scanner.yml:16` passes `secrets: inherit` to a callee that needs none (a separate least-privilege departure; not a merge_group matter).
- Reusable callees at the pinned shas: the standards `secret-scanner-reusable.yml@c65436ee…` has no event-specific logic at all (no `merge_group` branch, no `pull_request` reference apart from a doc comment, line 48). With a `merge_group` caller trigger it would scan full history on the queue commit; slower but not wrong. `hyperpolymath/cicd-suite` callees (`creusot-gate.yml@bf7dd95c`, `rust-ci.yml@bf7dd95c`) and standards `governance-reusable.yml@81dbf2dd` / `hypatia-scan-reusable.yml@81dbf2dd` were **not read** (cicd-suite was not attached). UNKNOWN whether they assume a PR payload.
- External apps: UNKNOWN.

### 5. Verdict

UNKNOWN. The required list could not be read, and the callee repos `hyperpolymath/cicd-suite` and the pinned `standards` governance and hypatia reusables were not read. What is known: no workflow has `merge_group`, so every required check from this repo's own workflows would stall the queue. Treat as NEEDS-WORKFLOW-CHANGES unless the live list is empty.

---

## 4. hyperpolymath/proven-cicd-and-workflows — NEEDS-WORKFLOW-CHANGES (and UNKNOWN for the live required list)

### 1. Required checks and rulesets

Live: **UNKNOWN** (API refused). Repo-declared evidence:
- `ci-gate-caller.yml:3` says `CI / gate` is "the one this repository's main ruleset requires" (a comment, not live data).
- Its own gate profile `profiles/ci-gate/hyperpolymath/proven-cicd-and-workflows.json` lists 11 native jobs: `governance`, `hygiene`, `languages`, `manifests` (main-estate-audit.yml); `Proven lock gate` (proven-lock-gate.yml); `rust supplemental secrets`, `shell supplemental secrets` (secret-scanner-legacy.yml); `controls` (secret-scanner-self-test.yml); `scan / gitleaks`, `scan / rust-secrets`, `scan / shell-secrets` (secret-scanner.yml).
- SR-005 in STANDING-RULES says the stamped `proven-lock-gate` workflow is present here. The workflow exists at `.github/workflows/proven-lock-gate.yml` (unverified live-required status).

Merge-queue rule: **UNKNOWN**.

### 2/3. Producer and merge_group

**Only `proven-self.yml` (job `proven`, which calls local `proven.yml`) has `merge_group`** (line 8, bare). This repo provides the shared gates that other repos call. Its own natives are not queue-ready:

| Profile native | Workflow | `merge_group`? |
|---|---|---|
| governance, hygiene, languages, manifests | main-estate-audit.yml (`on:` push, pull_request, workflow_call) | no |
| Proven lock gate | proven-lock-gate.yml | no |
| rust/shell supplemental secrets | secret-scanner-legacy.yml | no |
| controls | secret-scanner-self-test.yml | no |
| scan / gitleaks, rust-secrets, shell-secrets | secret-scanner.yml | no |
| CI / gate (the `CI / gate` status, from `ci-gate-caller.yml`) | ci-gate-caller.yml | **no** |

`ci-gate-caller.yml` `on:` (lines 5-17) has `pull_request`, `workflow_run` (list of 5 workflow names, none of which runs on `merge_group`), `schedule`, `workflow_dispatch`. With no `merge_group`, **the `CI / gate` status is never published on a queue commit**, and a ruleset requiring it would wait indefinitely. Its `gate` job's `if:` (:22) does not exclude `merge_group`, so adding the trigger is sufficient on the gate side.

### 4. Hazards

**`paths:` on `pull_request`** (callable checks that may never report): advisory-autofix-self-test.yml:17, :26; assurance-kernel.yml:8; code-hygiene-self-test.yml:11, :75; creusot-live-canary.yml:6; language-gates-self-test.yml:23, :59; scorecard-self-test.yml:8; secret-scanner-consumer-canaries.yml:7. (`labels.yml:24` is a push filter. `spark-gate.yml:110` is an input, not a trigger filter.) None of these is in the profile. Live-required status UNKNOWN.

**Event-keyed `if:` that would skip on merge_group**:
- `scorecard-reusable.yml:220`: job `pull-request` (`Run Scorecard PR`) with `if: github.event_name == 'pull_request'`. A caller that adds `merge_group` and requires this job would see it skipped, which reports as passing. Latent fail-open. Count: 1. The sibling job at :41 (`!= 'pull_request'`) runs on `merge_group`.
- `ci-gate-caller.yml:35`: `gate-pr` is PR-only (intentional, paired with `gate`).
- `assurance-kernel.yml:111, 117`: `workflow_dispatch` only. Not a gate hazard.

**Concurrency**:
- `assurance-kernel.yml:40-41`: group `assurance-kernel-${{ pull_request.number || run_id }}`, `cancel-in-progress: ${{ event_name == 'pull_request' }}`. On `merge_group` it falls to `run_id`. OK (no cross-cancel).
- `ci-gate.yml:106`: group includes `merge_group.head_sha`. OK.
- `secret-scanner.yml:15`: `secrets-${{ github.event_name }}-${{ github.ref }}`. OK.

**Reusables that assume a PR payload**:
- `ci-gate.yml` (reusable): fully merge_group-aware, with identity checks, and fails closed. `HANDOFF` is forced to 0 for `merge_group` (:574), so a slow check ends in a bounded wait and then a failure rather than a pending handoff. The gate polls up to 30 minutes by default.
- `secret-scanner-reusable.yml:30` (checkout `ref: pull_request.head.sha || github.sha`), `:91-92` and `:124` (`EXPECTED_SHA: pull_request.head.sha || github.sha`): on `merge_group` they fall back to `github.sha`, which is the queue commit. Consistent. `fast-pr` PR-range scanning is PR-only (:90-95), so a queue run scans full history inside `SCAN_TIMEOUT_SECONDS=180`. A timeout there would fail closed.
- `proven.yml` (reusable umbrella): `BASE_SHA` merge_group-aware (:261). `PR_LABELS` is null on `merge_group` (:295; `proven-bench-run.sh:62-70` also looks up labels via `commits/$SHA/pulls`, which is empty for a queue commit), so a bench in the "Acceptable" band cannot be approved in the queue and fails closed. `:302` is `!= 'pull_request'`, so artifact upload runs on a queue commit on the default branch only; fine.
- `main-estate-audit.yml` has `workflow_call` and is reused by other repos. Its internals were not traced for PR payload use. UNKNOWN.

**External apps**: UNKNOWN.

### 5. Verdict

NEEDS-WORKFLOW-CHANGES: `merge_group` is missing from ci-gate-caller.yml, main-estate-audit.yml, proven-lock-gate.yml, secret-scanner.yml, secret-scanner-legacy.yml and secret-scanner-self-test.yml. Live required list UNKNOWN. Because the repo ships the shared gates other repos call, a change to these reusables affects every pinned consumer only after they re-pin; the callers (rsr-template-repo and others) need their own `merge_group` triggers regardless.

---

## Cross-cutting findings (for the hub's list of beyond-repo items)

1. **Callers vs. callees**: a `merge_group` trigger must be added in the *caller* workflow. Callee `workflow_call` workflows cannot opt in themselves. That means every estate repo that calls `secret-scanner-reusable.yml` or the proven-cicd gates needs its own change. standards' own caller already has it; rsr-template-repo's inline copy has it; plasma-parser-writer's caller does not (and pins an older callee `c65436ee…` with no merge_group-specific scope logic).
2. **Skipped = passing** is real for reusable jobs conditioned `== 'pull_request'` (rsr governance.yml:108; proven-cicd scorecard-reusable.yml:220). They are not a live hole today only because the callers lack the trigger. A sweep that adds `merge_group:` to callers without reviewing those `if:` lines would create it. This suggests a pre-merge check ("every `if:` in a workflow with `merge_group` that mentions `pull_request` must be paired with a `merge_group` alternative"), which is a candidate gate for proven-cicd or standards. Not drafted here.
3. **Live data gaps** (need an owner or attached session): live rulesets and required checks, plus any existing merge-queue rule, for rsr-template-repo, plasma-parser-writer and proven-cicd-and-workflows; external GitHub App checks (SonarCloud, CodeRabbit, Codex) for all four; callees in `hyperpolymath/cicd-suite` (creusot-gate, rust-ci) and in standards at the pins plasma uses (governance-reusable and hypatia-scan-reusable `@81dbf2dd`).
4. **No empirical `merge_group` run exists anywhere I could see** (standards: `actions/runs?event=merge_group` returns 0). Before switching any repo on, run one throwaway queue with a deliberately failing check and a deliberately slow check, to observe: whether the required check name resolves on the queue commit, how long the gate polls, and how the `workflow_run` evaluator treats queue SHAs. Elegant option: a canary repo with the rsr template plus merge queue. Most dependable: standards (smallest required set, three checks, all already `merge_group`-triggered).
5. **Proof-style framing** (per the standing preference to look for a type or proof that fits): the invariant to enforce is "for every required context C, there exists a workflow W producing C with `merge_group ∈ on(W)` and no event-conditional skip on the path to C". That is checkable mechanically from the YAML plus the ruleset JSON. proven-cicd already has a profile format (`profiles/ci-gate/<owner>/<repo>.json`); a validator that enforces the invariant on profiles could live there. Not pursued here, and it needs the live ruleset to close the loop.
