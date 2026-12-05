<!-- SPDX-License-Identifier: CC-BY-SA-4.0 -->
# Best-practice survey for the estate (DRAFT)

Date: 2026-12-05. Status: survey only. No badge, certificate or attestation is held by any estate repo because of this document. Items marked VERIFY come from memory or one source and need a primary-source check before they are quoted.

## 1. How to read this

Three kinds of thing are mixed up under "accreditation". Keep them apart:

- **Practice frameworks**: you adopt and self-assess (OpenSSF Best Practices, OSPS Baseline, SLSA, NIST SSDF, OWASP SAMM/ASVS, Diataxis). No auditor. Cheap. Machine-checkable.
- **Attestations and registries**: self-declared and public (CSA STAR Level 1, CycloneDX/SPDX SBOMs, REUSE, VEX, CITATION.cff, OpenChain self-cert). No auditor, but a reviewer may read it.
- **Audited certifications and law**: an accredited third party certifies (ISO 9001/27001/42001, SOC 2, Cyber Essentials Plus) or a regulator can enforce (EU CRA, GDPR, NIS2, AI Act, Accessibility Act). Costly. Organisation-wide, not per repo.

Key insight for the plan: **most audited standards certify an organisation or a management system, not a repo.** Repos supply the evidence. So the efficient move is one controls library, with repo-level automation producing evidence for many frameworks at once.

## 2. Repo-level engineering practice (highest fit, lowest cost)

| Area | Source | What it asks of a repo | Effort | Notes |
|---|---|---|---|---|
| Open source security hygiene | OpenSSF Best Practices badge (passing/silver/gold) | Licence, docs, tests, vuln reporting, static analysis, signed releases | Low to high | Self-assessed on bestpractices.dev. Already in scope. |
| Tiered baseline | OpenSSF OSPS Baseline (levels 1-3, about 41 controls in 2025 text, VERIFY current version) | Access control, build and release, governance, legal, vuln mgmt | Low at L1 | Recommended minimum is L1. Self-attest. Good spine for the estate. |
| Automated scoring | OpenSSF Scorecard | Pinned deps, branch protection, token permissions, SAST, SBOM, signed releases | Low | Already failing on four mint PRs (step 2). |
| Build integrity | SLSA v1.x (build track L1-L3) | Provenance, hosted builds, isolated builds | Medium | GitHub artifact attestations and slsa-github-generator reach L2-L3. |
| Secure dev lifecycle | NIST SSDF SP 800-218 (v1.1; check for newer rev) | PO/PS/PW/RV practices | Medium | US federal buyers ask for this. CISA self-attestation form maps to it. |
| UK equivalent | NCSC Software Security Code of Practice (2025, VERIFY) | Secure design, build, deploy, communicate | Medium | Relevant given UK-based owner. |
| App security verification | OWASP ASVS (v5.0, 2025), SAMM, MASVS if mobile | Verification requirements by level | Medium | Only for repos that ship services. |
| Supply-chain signing | Sigstore (cosign, gitsign), in-toto | Signed artifacts and attestations | Low to medium | Keyless signing works in GitHub Actions. |
| SBOM | CycloneDX (ECMA-424) and SPDX 3.0 | One SBOM per release | Low | Syft, cdxgen, GitHub dependency graph export. |
| Vuln exchange | VEX (CycloneDX VEX, OpenVEX, CSAF) | State exploitability per CVE | Low | Feeds CRA reporting. |
| Licence compliance | REUSE spec, SPDX identifiers | Every file has licence and copyright | Low | SR-009 dual-licence conflict is an open item here. |
| Licence process | OpenChain ISO/IEC 5230 and ISO/IEC 18974 (security assurance) | A written OSS compliance programme | Medium | Self-certifiable through the OpenChain site. |
| Vulnerability handling | ISO/IEC 29147 (disclosure), 30111 (handling), SECURITY.md, CVE CNA or GitHub advisories, security.txt (RFC 9116) | Intake, triage, fix, disclose | Low | Required in practice by CRA and Best Practices. |
| Dependency hygiene | Dependabot/Renovate, OSV-Scanner, pinned actions by SHA | Updates and pinning | Low | Scorecard checks these. |
| Secrets and repo settings | GitHub secret scanning, push protection, rulesets, CODEOWNERS | Branch protection, required review | Low | Already enforced via estate rules. |
| Reproducibility | reproducible-builds.org, lockfiles, hermetic builds | Same source gives same bits | High | SLSA L4-style aim. Optional. |
| Quality model | ISO/IEC 25010 (product quality), 25040 (evaluation) | Define and measure quality attributes | Medium | A vocabulary more than a certificate. |
| Testing maturity | ISTQB, TMMi, mutation and property testing, coverage thresholds | Test strategy and evidence | Medium | Property tests suit formal-methods repos like idris2x. |
| Delivery performance | DORA metrics, SPACE | Lead time, deploy frequency, change fail rate, MTTR | Low | Can be computed from git/CI data. |
| Docs quality | Diataxis, Docs-as-code, ISO/IEC/IEEE 26514, README/CONTRIBUTING/CODE_OF_CONDUCT/SECURITY/SUPPORT/GOVERNANCE | Complete community health files | Low | Best Practices and OSPS both need these. |
| Release hygiene | SemVer, Keep a Changelog, Conventional Commits, signed tags | Predictable releases | Low | |
| Accessibility | WCAG 2.2 AA, EN 301 549, VPAT/ACR | For any repo with a UI or docs site | Medium | European Accessibility Act applies to some products and services since 28 June 2025. |
| Sustainability | Green Software Foundation SCI (ISO/IEC 21031:2024), GHG Protocol | Carbon intensity per software unit | Low to medium | Optional, ESG-facing. |
| Research and data software | FAIR4RS, CITATION.cff, CodeMeta, Zenodo DOI, Software Heritage archive, JOSS | Citable, archived, described | Low | Fits a "metadatastician" estate well. |
| Data and metadata | DCAT, schema.org, ISO 8000 data quality, DAMA-DMBOK | Dataset description and quality | Medium | Only for repos that ship datasets. |
| Formal and high-assurance | Common Criteria, DO-178C, ISO 26262, IEC 61508 | Domain certifications | Very high | Out of scope unless a customer needs it. |
| AI components | NIST AI RMF 1.0, ISO/IEC 42001, ISO/IEC 23894 (AI risk), 5338 (AI lifecycle), model/data cards, OpenSSF model signing | Governance of AI use | Medium to high | Only where repos use or ship AI. |

## 3. Organisation-level management systems (audited, cover "functional" areas)

These are what an auditor would certify. A repo estate contributes evidence but cannot earn them alone.

| Function | Standard or framework | Audited? | Scope note |
|---|---|---|---|
| Quality management | ISO 9001:2015 (a revision is in progress; VERIFY stage), CMMI v3, Lean/Six Sigma, ISO/IEC/IEEE 12207 and 15288, ISO/IEC 33000 (process assessment) | ISO 9001 and CMMI appraisal: yes | ISO 9001 is the generic quality anchor. ISO/IEC 90003 gives software guidance for it. |
| Information security | ISO/IEC 27001:2022 (+ Amd 1:2024 climate), 27002 controls, 27017 (cloud), 27018 (PII in cloud), 27034 (app security) | Yes | Statement of Applicability is the key document. |
| Privacy | GDPR/UK GDPR, ISO/IEC 27701 (standalone since 2025, VERIFY), ISO/IEC 29100 | 27701: yes | Law applies regardless of certificate. |
| Service assurance | SOC 2 Type II (Trust Services Criteria), SOC 3 (public report derived from SOC 2), CSA STAR L1 (self), L2 (audited), CSA CCM and CAIQ v4 | SOC 2, STAR L2: yes. STAR L1: no | Already in scope for step 4-5. |
| AI governance | ISO/IEC 42001:2023, NIST AI RMF, EU AI Act | 42001: yes | AI Act high-risk dates are moving (see section 5). |
| IT service mgmt | ISO/IEC 20000-1:2018, ITIL 4, SRE practice | 20000: yes | Needed only if you run a service for others. |
| Continuity | ISO 22301:2019, ISO/IEC 27031 | Yes | Backup, restore tests, DR runbooks give the evidence. |
| Risk | ISO 31000, NIST CSF 2.0 (adds Govern function), NIST RMF / SP 800-53 r5 | Not certifiable | Use as the risk vocabulary for all of the above. |
| Compliance and ethics | ISO 37301 (compliance mgmt), ISO 37001 (anti-bribery), ISO 37002 (whistleblowing) | 37301 and 37001: yes | Relevant once there is a company with staff or contractors. |
| Human resources | ISO 30414 (human capital reporting), ISO 45001 (OH&S), ISO 10667 (assessment), ISO 10018 (people engagement), ISO 45003 (psychological health), Investors in People, SFIA skills framework, NIST NICE framework SP 800-181 | 45001, IiP: yes. Others: no | For a very small team this is mostly policy docs: onboarding, offboarding, access review, training record, background checks as local law allows. SOC 2 and 27001 both ask for these. |
| Supplier management | ISO/IEC 27036, SOC 2 vendor controls, CRA due diligence on components | Evidence only | Maps to dependency policy and SBOM review. |
| Environment and energy | ISO 14001, ISO 50001, B Corp, GHG Protocol | 14001, 50001, B Corp: yes | Optional. |
| Innovation | ISO 56002 | Not usually | Optional. |
| Finance and controls | SOC 1 / ISAE 3402, Cyber Essentials (UK) | Yes | Only if you process customer financial reporting. |
| UK baseline security | Cyber Essentials and Cyber Essentials Plus, NCSC CAF | CE: self-assessed with certifying body. CE Plus: audited | Cheap, fast, UK public sector asks for it. Good first audited step. |
| Sector regimes | PCI DSS 4.0.1, HIPAA, FedRAMP, TISAX, DORA (EU finance), ISO 27799 | Mostly yes | Only if a customer in that sector exists. |

## 4. Law and regulation that bite on repos

| Regime | Why a repo owner cares | Key dates (VERIFY before quoting) |
|---|---|---|
| EU Cyber Resilience Act | Applies to manufacturers of products with digital elements placed on the EU market. Open-source "stewards" have lighter duties. Non-commercial hobby code is outside scope. | In force 10 Dec 2024. Reporting of actively exploited vulnerabilities and severe incidents applies from 11 Sep 2026 (already live). Main obligations from 11 Dec 2027. Conformity assessment bodies from 11 Jun 2026. |
| EU AI Act | Only for repos that ship or deploy AI systems | Digital Omnibus defers high-risk obligations. Sources disagree on whether adopted. Outer dates 2 Dec 2027 or 2 Aug 2028. |
| NIS2 | Applies to essential and important entities and flows down to suppliers | National transposition varies. |
| GDPR / UK GDPR | Any repo handling personal data | In force. |
| EU Data Act | Connected products and data sharing | Applies from Sep 2025. |
| EU Accessibility Act | Digital products and services in scope | Applies since 28 Jun 2025. |
| EU Product Liability Directive (2024) | Software is a "product" | Transposition by Dec 2026. |
| US Secure by Design, CISA attestation, EO 14028 | Federal customers | Policy shifts with administration. |
| Export controls on crypto | Repos with strong crypto | Check EAR/UK rules per repo. |

## 5. Governance and community (open-source health)

- CHAOSS metrics (bus factor, response time, contributor diversity).
- OpenSSF Best Practices gold adds two-person review and bus factor of 2+.
- Governance docs: GOVERNANCE.md, MAINTAINERS, succession plan, CLA or DCO policy, code of conduct (Contributor Covenant), SUPPORT.md.
- Foundation maturity models (CNCF, Apache, Linux Foundation) as a reference for graduation criteria.
- Decision records (ADR/MADR), RFC process, deprecation policy.

## 6. Where the frameworks overlap (the "control once, map many" idea)

| Estate control | Satisfies, in whole or part |
|---|---|
| Branch protection, required review, CODEOWNERS | Scorecard, Best Practices, OSPS, SOC 2 CC8, ISO 27001 A.8.32, SSDF PW, CRA |
| Signed commits and tags, signed releases | Scorecard, Best Practices silver/gold, SLSA, SSDF PS |
| Pinned CI actions, least-privilege tokens | Scorecard, OSPS, SLSA, ISO 27001 A.8.9, SOC 2 CC6 |
| SBOM per release + VEX | CRA, SSDF PS.3, OSPS L2+, Scorecard (SBOM check), CISA |
| SECURITY.md + disclosure process | Best Practices, OSPS, CRA Art. 13/14, ISO 29147, 27001 |
| REUSE/SPDX + licence policy | Best Practices, OSPS legal, OpenChain 5230 |
| SAST, secret scanning, dependency scanning | Best Practices, Scorecard, SSDF PW.7/8, SOC 2 CC7 |
| Provenance attestations | SLSA, SSDF PS.2, CRA technical file |
| Access review, joiner/mover/leaver log | SOC 2 CC6, ISO 27001 A.5/A.8, OSPS access control |
| Incident and change logs | SOC 2 CC7/CC8, ISO 27001, ISO 22301, CRA reporting |
| Risk register and policy set | ISO 27001, 42001, 9001, SOC 2, NIST CSF Govern |

OSCAL (NIST's machine-readable control format) is the natural way to store the mapping once and generate each framework view. Good fit for an estate that already uses machine-readable files.

## 7. What "best of the best" looks like in practice

The most credible repo-level stack today, in order of cost:

1. OSPS Baseline L1, Scorecard 7+/10, Best Practices passing.
2. REUSE compliant, SBOM and VEX per release, SECURITY.md, signed releases, SLSA L2 provenance.
3. Best Practices silver/gold, OSPS L2-L3, SLSA L3, OpenChain self-cert, CITATION.cff and Zenodo archive.
4. Org layer: policy set, risk register, supplier and access reviews, Cyber Essentials (Plus), then ISO 27001 or SOC 2 Type II, then 42001 and 9001 if the business needs them.

Do not skip to layer 4: auditors ask for the layer 1-3 evidence anyway.

## 8. Cautions

- Never write "certified", "compliant" or show a badge until it is issued or the self-assessment is submitted and published.
- "Compliant with" a framework is a claim. Use "aligned with" or "self-assessed against" and link the evidence.
- CRA scope depends on whether a repo is a commercial product placed on the EU market. Needs a legal read per repo.
- Standards behind paywalls (ISO, IEC) cost money. NIST, OpenSSF, SLSA, OWASP, CSA, CISA, NCSC are free.
- Cost and calendar of audits are driven by headcount, scope and auditor, not repo count.

## 9. Suggested next step

Turn this into an estate plan: classify every repo by tier (product shipped, library, docs/data, experiment), assign each tier a target stack from section 7, and build one shared controls map plus reusable workflows in the standards repo. Needs the repo list and the owner's answers on audit appetite and EU market exposure.

## Sources checked today

- CRA reporting start: https://digital-strategy.ec.europa.eu/en/policies/cra-reporting and https://www.traverssmith.com/knowledge/knowledge-container/the-eu-cyber-resilience-acts-vulnerability-and-incident-reporting-requirements-are-now-live/
- OSPS Baseline: https://baseline.openssf.org/
- AI Act omnibus: https://www.orrick.com/ja-JP/Insights/2026/07/EU-AI-Act-Update-Digital-Omnibus-Finalizes-8-Compliance-Changes and https://www.gibsondunn.com/eu-ai-act-omnibus-agreement
- ISO 27001 Amd 1: https://www.iso.org/standard/88435.html
