<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
# Estate accreditation plan (DRAFT v0)

Date: 2026-12-05. Status: plan only. Nothing is certified, attested or badged. Owner answers: aim for ISO 27001 or SOC 2; some products go to EU users.

## Principle

Audited standards certify an organisation, not a repo. Repos produce evidence. So: build one controls map and shared automation once, then apply it to every repo by tier.

## Phase 0: inventory (2 weeks)

- Get the repo list with owner, language, type and EU-market status. This session cannot list orgs (API is repo-scoped), so take it from chora-registry or the hub.
- Tier each repo: T1 shipped product or service; T2 library or tool others depend on; T3 docs, data, standards; T4 experiment or archived.
- Mark each T1 and T2 repo: placed on EU market commercially? (CRA scope, needs legal read.)
- Decide the ISMS boundary: which repos, people, systems and suppliers are in scope for ISO 27001 / SOC 2.

## Phase 1: estate baseline in code (weeks 2-8, all repos, mostly automated)

Delivered as reusable workflows and a template in `metadatastician/standards`, applied by the existing applier. Draft PRs only.

1. Community health files: SECURITY.md, CONTRIBUTING, CODE_OF_CONDUCT, GOVERNANCE, SUPPORT.
2. REUSE/SPDX check (respect SR-009: new files only, no header sweep).
3. Scorecard workflow plus badge (fixes the four failing mint PRs first).
4. Actions pinned by SHA, least-privilege tokens, Dependabot or Renovate, secret scanning.
5. SBOM (CycloneDX) per release, plus VEX where a repo has known CVEs.
6. Signed tags and releases, then SLSA provenance attestations (target L2, then L3 for T1).
7. OSPS Baseline L1 self-attestation per repo; L2 for T1 and T2.

Exit: Scorecard 7+, OSPS L1 on every non-archived repo.

## Phase 2: badges and public attestations (weeks 4-12, parallel)

- OpenSSF Best Practices passing for T1/T2, starting with mpsci, ijson-jcs, kyq, idris2x (owner submits).
- Silver for T1 once two-person review is real.
- CITATION.cff, Zenodo DOI, Software Heritage for T3 and research repos.
- OpenChain 5230/18974 self-cert (one for the estate, not per repo).
- CSA CAIQ v4 and STAR Level 1 (one document for the estate, owner submits).

## Phase 3: organisation layer (months 3-9)

Same work serves ISO 27001 and SOC 2. Do it once.

1. Scope and risk method (ISO 31000 style), risk register, Statement of Applicability draft.
2. Policy set (about 20): access control, change, SDLC, vulnerability, incident, backup and continuity, supplier, HR security, data classification, privacy, AI use, acceptable use.
3. People controls: onboarding and offboarding, training record, background checks as law allows, access reviews, MFA everywhere.
4. Evidence automation: export branch-protection, review, CI and access data from GitHub into dated evidence packs.
5. Supplier register including dependencies and SaaS.
6. Internal audit and management review (ISO needs both, SOC 2 wants the same discipline).
7. Pick path: ISO 27001 (stage 1 and 2 audit, 3-year cycle) or SOC 2 (Type I, then Type II after 3-12 month observation window). SOC 3 comes from the SOC 2 report. Choose by who is asking: EU/UK buyers lean ISO; US buyers lean SOC 2. Optional: UK Cyber Essentials Plus as a cheap first audited step.
8. Auditor selection is an owner decision (accredited body for ISO; CPA firm for SOC 2).

## Phase 4: EU Cyber Resilience Act (start now for T1 EU products)

- Reporting duties for actively exploited vulnerabilities and severe incidents have applied since 2026-09-11. Needs a live intake, triage and ENISA single reporting platform procedure now. VERIFY stage deadlines in Article 14.
- Main obligations apply from 2027-12-11: risk assessment, technical file, SBOM, secure-by-default, 5-year support statement, conformity assessment, CE marking.
- Per T1 EU repo: classify (default, important class I/II, critical), then build technical file from Phase 1 evidence.
- Open-source steward rules may apply to non-commercial repos. Needs legal advice.

## Phase 5: optional extensions (as needed)

- ISO/IEC 42001 and AI Act mapping, only for repos that ship or use AI (check Digital Omnibus dates).
- ISO 22301 and ISO 9001 if a customer asks. 9001 revision is pending, VERIFY.
- ISO 27701 or full GDPR programme if personal data is handled.
- Accessibility (WCAG 2.2 AA, VPAT) for UI repos.

## Effort shape (rough, to be refined after Phase 0)

| Phase | Mostly done by | Owner time |
|---|---|---|
| 0 Inventory | Sessions | Hours (answer selectors) |
| 1 Baseline | Sessions via draft PRs | Review and merge |
| 2 Badges | Sessions draft; owner submits | A few hours per site |
| 3 Org layer | Sessions draft policies; owner approves and operates | Real ongoing work plus audit fees |
| 4 CRA | Sessions plus legal review | Legal fees |

## Decisions I need from the owner (by selector, one at a time)

1. Source of the repo list (chora-registry, or hub supplies).
2. ISO 27001 vs SOC 2 first, or Cyber Essentials Plus first.
3. Whether a legal entity and staff exist yet (HR and supplier controls depend on it).
4. Which repos are commercial EU products (CRA scope).

## Risks

- Scope creep: certifying everything. Keep the ISMS boundary small.
- Claiming too early. No badge or certificate wording until issued.
- Header sweeps conflicting with SR-009 and the licence policy.
- Hand-run evidence goes stale. Automate collection.

## Phase 0 progress (2026-12-05)

- Owner answers: repo list from chora-registry; entity is a company with no staff.
- Read `hyperpolymath/chora-registry` seed (`verisim/seed/chora-registry_praxis.deed`, read-only clone). It registers 330 repos: 308 hyperpolymath, 17 catachresis-colloquium, 5 metadatastician. Primary clade counts: dx 81, rm 38, ap 37, nl 36, fv 31, ix 26, gv 16, sc 16, gm 15, pt 15, ax 11, db 8.
- Extracted list (owner, name, clade, description): `/tmp/claude-0/-home-user/1ebfad17-a2aa-5bb6-810b-1964623453ad/scratchpad/estate-repos.tsv`.
- GAP: the seed does not list mpsci, ijson-jcs, kyq, idris2x, first-post, git-logistics-office, subsystem-warrior or odraz. The registry lags the estate, or those repos live elsewhere. Need the real full list before tiering.
- Company with no staff: HR controls reduce to owner and contractor controls. SOC 2 stays possible but ISO 27001 is the simpler first audit.
