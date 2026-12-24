// SPDX-License-Identifier: MPL-2.0
//! `estate rulesets plan`: compare each repository's live rulesets with the
//! aspect catalog in `config/rulesets/aspects/`, report what each missing
//! aspect would have blocked, and (with `--apply`) add the missing ones.
//!
//! The tool only ever *creates* rulesets, and only disabled ones: it refuses a
//! catalog body that is not `enforcement: disabled` with no bypass actors, and
//! it never sends PUT, PATCH or DELETE. Switching a ruleset on stays a person's
//! decision. Rule of the ruleset canon: a floor is a standalone ruleset added
//! beside richer ones, never an edit to them.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};

use crate::lookup::{Entry, Gh};
use crate::remote::valid_segment;

#[derive(Debug, Clone)]
pub struct Aspect {
    pub name: String,
    pub target: String,
    pub include: Vec<String>,
    pub exclude: Vec<String>,
    pub rules: BTreeSet<String>,
    /// From `aspects/optin/`: applied only when named with `--aspect`.
    pub optin: bool,
    /// The exact body that is sent.
    pub body: String,
}

fn strings(v: &serde_json::Value) -> Result<Vec<String>, String> {
    v.as_array()
        .ok_or("expected an array")?
        .iter()
        .map(|s| {
            s.as_str()
                .map(str::to_string)
                .ok_or_else(|| "expected strings".to_string())
        })
        .collect()
}

/// Parse and vet one catalog body.
pub fn parse_aspect(text: &str, optin: bool) -> Result<Aspect, String> {
    let v: serde_json::Value = serde_json::from_str(text).map_err(|e| format!("not JSON: {e}"))?;
    let name = v["name"].as_str().ok_or("no name")?.to_string();
    if !name.starts_with("Aspect-") {
        return Err(format!("{name}: aspect names start with Aspect-"));
    }
    if v["enforcement"].as_str() != Some("disabled") {
        return Err(format!("{name}: the catalog only holds disabled rulesets; switching one on is a person's decision"));
    }
    if v["bypass_actors"].as_array().map(Vec::len) != Some(0) {
        return Err(format!(
            "{name}: an aspect has bypass_actors: [] (a floor nobody can walk through)"
        ));
    }
    let target = v["target"].as_str().ok_or("no target")?.to_string();
    if target != "branch" && target != "tag" {
        return Err(format!("{name}: target must be branch or tag"));
    }
    let include = strings(&v["conditions"]["ref_name"]["include"])
        .map_err(|e| format!("{name}: include: {e}"))?;
    let exclude = strings(&v["conditions"]["ref_name"]["exclude"])
        .map_err(|e| format!("{name}: exclude: {e}"))?;
    let rules: BTreeSet<String> = v["rules"]
        .as_array()
        .ok_or("no rules")?
        .iter()
        .map(|r| {
            r["type"]
                .as_str()
                .map(str::to_string)
                .ok_or_else(|| format!("{name}: a rule has no type"))
        })
        .collect::<Result<_, _>>()?;
    if rules.is_empty() {
        return Err(format!("{name}: no rules"));
    }
    Ok(Aspect {
        name,
        target,
        include,
        exclude,
        rules,
        optin,
        body: text.trim_end().to_string(),
    })
}

/// Load `dir/*.json` and `dir/optin/*.json`, refusing the whole catalog on any bad file.
pub fn load_catalog(dir: &Path) -> Result<Vec<Aspect>, String> {
    let mut out = Vec::new();
    for (sub, optin) in [(dir.to_path_buf(), false), (dir.join("optin"), true)] {
        let Ok(entries) = fs::read_dir(&sub) else {
            if optin {
                continue;
            }
            return Err(format!("cannot read the aspect catalog {}", sub.display()));
        };
        let mut files: Vec<PathBuf> = entries
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.extension().is_some_and(|x| x == "json"))
            .collect();
        files.sort();
        for f in files {
            let text = fs::read_to_string(&f).map_err(|e| format!("{}: {e}", f.display()))?;
            out.push(parse_aspect(&text, optin).map_err(|e| format!("{}: {e}", f.display()))?);
        }
    }
    let mut names = BTreeSet::new();
    for a in &out {
        if !names.insert(a.name.to_ascii_lowercase()) {
            return Err(format!("two catalog files are both named {}", a.name));
        }
    }
    if out.is_empty() {
        return Err(format!("the aspect catalog {} is empty", dir.display()));
    }
    Ok(out)
}

/// `owner/name` lines; `#` starts a comment.
pub fn read_list(path: &Path, required: bool) -> Result<BTreeSet<String>, String> {
    match fs::read_to_string(path) {
        Ok(t) => Ok(t
            .lines()
            .map(|l| {
                l.split('#')
                    .next()
                    .unwrap_or("")
                    .trim()
                    .to_ascii_lowercase()
            })
            .filter(|l| !l.is_empty())
            .collect()),
        Err(_) if !required => Ok(BTreeSet::new()),
        // An absent exclusion list cannot be told apart from an empty one.
        Err(e) => Err(format!(
            "cannot read {}: {e}; refusing to run without it",
            path.display()
        )),
    }
}

/// GitHub's ref-name patterns: `~ALL`, `~DEFAULT_BRANCH`, or fnmatch with `*` and `**`.
pub fn ref_matches(pattern: &str, full_ref: &str, default_ref: &str) -> bool {
    match pattern {
        "~ALL" => true,
        "~DEFAULT_BRANCH" => full_ref == default_ref,
        p => glob(p.as_bytes(), full_ref.as_bytes()),
    }
}

fn glob(p: &[u8], s: &[u8]) -> bool {
    match p.first() {
        None => s.is_empty(),
        Some(b'*') if p.get(1) == Some(&b'*') => (0..=s.len()).any(|i| glob(&p[2..], &s[i..])),
        Some(b'*') => (0..=s.len())
            .take_while(|&i| i == 0 || s[i - 1] != b'/')
            .any(|i| glob(&p[1..], &s[i..])),
        Some(b'?') => !s.is_empty() && s[0] != b'/' && glob(&p[1..], &s[1..]),
        Some(c) => s.first() == Some(c) && glob(&p[1..], &s[1..]),
    }
}

pub fn in_scope(a: &Aspect, full_ref: &str, default_ref: &str) -> bool {
    a.include
        .iter()
        .any(|p| ref_matches(p, full_ref, default_ref))
        && !a
            .exclude
            .iter()
            .any(|p| ref_matches(p, full_ref, default_ref))
}

#[derive(Debug, Clone)]
pub struct Live {
    pub id: String,
    pub name: String,
    pub source_type: String,
    pub target: String,
    pub enforcement: String,
    /// `None` when the bypass list could not be read.
    pub bypass: Option<usize>,
    pub include: Vec<String>,
    pub exclude: Vec<String>,
    pub rules: BTreeSet<String>,
}

const SEP: char = '\u{1f}';

fn parse_live(id: &str, source_type: &str, row: &str) -> Result<Live, String> {
    let f: Vec<&str> = row.split('\t').collect();
    if f.len() != 7 {
        return Err(format!("ruleset {id}: unexpected answer {row:?}"));
    }
    let list = |s: &str| {
        s.split(SEP)
            .filter(|x| !x.is_empty())
            .map(str::to_string)
            .collect::<Vec<_>>()
    };
    Ok(Live {
        id: id.to_string(),
        name: f[0].to_string(),
        target: f[1].to_string(),
        enforcement: f[2].to_string(),
        bypass: f[3].parse().ok(),
        include: list(f[4]),
        exclude: list(f[5]),
        rules: f[6]
            .split(',')
            .filter(|x| !x.is_empty())
            .map(str::to_string)
            .collect(),
        source_type: source_type.to_string(),
    })
}

const JQ_LIVE: &str = r#"[.name, .target, .enforcement, (if .bypass_actors == null then "?" else (.bypass_actors|length|tostring) end), ((.conditions.ref_name.include // [])|join("\u001f")), ((.conditions.ref_name.exclude // [])|join("\u001f")), ([.rules[]?.type]|join(","))] | @tsv"#;

/// Every ruleset in force on a repository, its own and inherited ones, each
/// read individually: the list endpoint omits rules and bypass actors.
pub fn live_rulesets(gh: &Gh, repo: &str) -> Result<Vec<Live>, String> {
    let list = gh
        .api_text(&[
            "--paginate",
            &format!("repos/{repo}/rulesets?includes_parents=true&per_page=100"),
            "--jq",
            r#".[] | [(.id|tostring), (.source_type // "")] | @tsv"#,
        ])
        .map_err(|e| format!("cannot list rulesets of {repo}: {e}"))?;
    let mut out = Vec::new();
    for line in list.lines().filter(|l| !l.trim().is_empty()) {
        let (id, source) = line.split_once('\t').unwrap_or((line, ""));
        if !id.chars().all(|c| c.is_ascii_digit()) {
            return Err(format!("unexpected ruleset id {id:?} on {repo}"));
        }
        let row = gh
            .api_text(&[
                &format!("repos/{repo}/rulesets/{id}?includes_parents=true"),
                "--jq",
                JQ_LIVE,
            ])
            .map_err(|e| format!("cannot read ruleset {id} of {repo}: {e}"))?;
        out.push(parse_live(id, source, row.trim_end_matches(['\n', '\r']))?);
    }
    Ok(out)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Coverage {
    /// A ruleset of the same name exists.
    Present {
        id: String,
        enforcement: String,
        source_type: String,
    },
    /// An active, zero-bypass ruleset of the same target already enforces
    /// every rule of the aspect on at least the same refs.
    Covered {
        by: String,
    },
    Missing,
}

pub fn coverage(a: &Aspect, live: &[Live]) -> Coverage {
    if let Some(l) = live.iter().find(|l| l.name.eq_ignore_ascii_case(&a.name)) {
        return Coverage::Present {
            id: l.id.clone(),
            enforcement: l.enforcement.clone(),
            source_type: l.source_type.clone(),
        };
    }
    for l in live {
        let broad = l.include.iter().any(|p| p == "~ALL")
            && l.exclude.iter().all(|x| a.exclude.contains(x));
        if l.enforcement == "active"
            && l.bypass == Some(0)
            && !l.source_type.is_empty()
            && l.target == a.target
            && broad
            && a.rules.is_subset(&l.rules)
        {
            return Coverage::Covered { by: l.name.clone() };
        }
    }
    Coverage::Missing
}

/// What the aspect would have refused recently, read from the repository's
/// activity: the stand-in for GitHub's Enterprise-only "evaluate" mode.
pub fn evidence(
    gh: &Gh,
    repo: &str,
    default_branch: &str,
    a: &Aspect,
) -> Vec<Result<String, String>> {
    let mut out = Vec::new();
    if a.target != "branch" {
        out.push(Ok(
            "no evidence source: GitHub's activity API reports branches, not tags".into(),
        ));
        return out;
    }
    let default_ref = format!("refs/heads/{default_branch}");
    let activity = |kind: &str| -> Result<Vec<String>, String> {
        gh.api_text(&[
            "--paginate",
            &format!("repos/{repo}/activity?activity_type={kind}&time_period=quarter&per_page=100"),
            "--jq",
            ".[] | .ref",
        ])
        .map(|t| {
            t.lines()
                .filter(|l| !l.is_empty())
                .map(str::to_string)
                .collect()
        })
        .map_err(|e| format!("cannot read {kind} activity of {repo}: {e}"))
    };
    let summarise = |what: &str, refs: Vec<String>| -> String {
        let hits: Vec<String> = refs
            .into_iter()
            .filter(|r| in_scope(a, r, &default_ref))
            .collect();
        if hits.is_empty() {
            return format!("would have blocked no {what} in the last 90 days");
        }
        // Group by the branch's first path segment (claude/*, fix/*), largest first,
        // so the report shows whose workflow an aspect would break.
        let mut groups: BTreeMap<String, usize> = BTreeMap::new();
        for r in &hits {
            let b = r.trim_start_matches("refs/heads/");
            let g = match b.split_once('/') {
                Some((p, _)) => format!("{p}/*"),
                None => b.to_string(),
            };
            *groups.entry(g).or_default() += 1;
        }
        let mut ranked: Vec<(String, usize)> = groups.into_iter().collect();
        ranked.sort_by(|x, y| y.1.cmp(&x.1).then_with(|| x.0.cmp(&y.0)));
        let shown: Vec<String> = ranked
            .iter()
            .take(6)
            .map(|(g, n)| format!("{g} {n}"))
            .collect();
        format!(
            "would have blocked {} {what} in the last 90 days ({}{})",
            hits.len(),
            shown.join(", "),
            if ranked.len() > shown.len() {
                ", ..."
            } else {
                ""
            }
        )
    };

    if a.rules.contains("non_fast_forward") {
        out.push(activity("force_push").map(|r| summarise("force-push(es)", r)));
    }
    if a.rules.contains("update") || a.rules.contains("creation") {
        out.push(activity("push").map(|r| summarise("push(es)", r)));
    }
    if a.rules.contains("deletion") {
        out.push(activity("branch_deletion").map(|r| summarise("branch deletion(s)", r)));
    }
    if a.rules.contains("required_signatures") {
        out.push(unsigned_heads(gh, repo, &default_ref, a));
    }
    out
}

const MAX_HEADS: usize = 50;

fn unsigned_heads(gh: &Gh, repo: &str, default_ref: &str, a: &Aspect) -> Result<String, String> {
    let text = gh
        .api_text(&[
            "--paginate",
            &format!("repos/{repo}/branches?per_page=100"),
            "--jq",
            r#".[] | [.name, .commit.sha] | @tsv"#,
        ])
        .map_err(|e| format!("cannot list branches of {repo}: {e}"))?;
    let branches: Vec<(String, String)> = text
        .lines()
        .filter_map(|l| l.split_once('\t'))
        .map(|(n, s)| (n.to_string(), s.to_string()))
        .filter(|(n, _)| in_scope(a, &format!("refs/heads/{n}"), default_ref))
        .collect();
    let mut unsigned = Vec::new();
    for (name, sha) in branches.iter().take(MAX_HEADS) {
        if !sha.chars().all(|c| c.is_ascii_hexdigit()) {
            return Err(format!("unexpected commit id {sha:?} on {repo}"));
        }
        let v = gh
            .api_text(&[
                &format!("repos/{repo}/commits/{sha}"),
                "--jq",
                ".commit.verification.verified|tostring",
            ])
            .map_err(|e| format!("cannot read commit {sha} of {repo}: {e}"))?;
        if v.trim() != "true" {
            unsigned.push(name.clone());
        }
    }
    let checked = branches.len().min(MAX_HEADS);
    let of = if branches.len() > MAX_HEADS {
        format!(" (checked {checked} of {})", branches.len())
    } else {
        String::new()
    };
    let shown: Vec<&str> = unsigned.iter().take(5).map(String::as_str).collect();
    Ok(if unsigned.is_empty() {
        format!("every branch head is signed{of}")
    } else {
        format!(
            "{} of {checked} branch heads are unsigned and would refuse their next push{of} ({}{})",
            unsigned.len(),
            shown.join(", "),
            if unsigned.len() > shown.len() {
                ", ..."
            } else {
                ""
            }
        )
    })
}

/// Create one disabled ruleset and read it back.
pub fn create(gh: &Gh, repo: &str, a: &Aspect) -> Result<String, String> {
    let id = gh
        .api_input(
            &[
                &format!("repos/{repo}/rulesets"),
                "-X",
                "POST",
                "--input",
                "-",
                "--jq",
                ".id|tostring",
            ],
            &a.body,
        )
        .map_err(|e| format!("create refused: {e}"))?;
    let id = id.trim().to_string();
    if id.is_empty() || !id.chars().all(|c| c.is_ascii_digit()) {
        return Err(format!("create returned no ruleset id ({id:?})"));
    }
    let row = gh
        .api_text(&[&format!("repos/{repo}/rulesets/{id}"), "--jq", JQ_LIVE])
        .map_err(|e| format!("created ruleset {id} could not be read back: {e}"))?;
    let l = parse_live(&id, "Repository", row.trim_end_matches(['\n', '\r']))?;
    if l.name != a.name
        || l.enforcement != "disabled"
        || l.rules != a.rules
        || l.bypass != Some(0)
        || l.target != a.target
    {
        return Err(format!(
            "ruleset {id} reads back as {} / {} / rules {:?} / bypass {:?}; check it by hand",
            l.name, l.enforcement, l.rules, l.bypass
        ));
    }
    Ok(id)
}

pub struct Row {
    pub status: &'static str,
    pub repo: String,
    pub aspect: String,
    pub detail: String,
}

pub struct PlanInput<'a> {
    pub gh: &'a Gh,
    pub repos: Vec<Entry>,
    pub aspects: Vec<Aspect>,
    pub hold: BTreeSet<String>,
    pub gcrypt: BTreeSet<String>,
    pub apply: bool,
    pub evidence: bool,
}

pub fn plan(p: &PlanInput) -> Vec<Row> {
    let mut rows = Vec::new();
    let mut add = |status, repo: &str, aspect: &str, detail: String| {
        rows.push(Row {
            status,
            repo: repo.to_string(),
            aspect: aspect.to_string(),
            detail,
        })
    };
    for e in &p.repos {
        let repo = &e.full_name;
        let lower = repo.to_ascii_lowercase();
        let name = lower.split_once('/').map(|(_, n)| n).unwrap_or("");
        if name == "007" {
            add(
                "SKIP",
                repo,
                "-",
                "the 007 repository is out of scope".into(),
            );
            continue;
        }
        if e.archived {
            add("SKIP", repo, "-", "archived".into());
            continue;
        }
        if e.fork {
            add("SKIP", repo, "-", "a fork: third-party, left alone".into());
            continue;
        }
        if p.hold.contains(&lower) {
            add(
                "HOLD",
                repo,
                "-",
                "on the hold list (config/rulesets/aspects/hold.txt)".into(),
            );
            continue;
        }
        if p.gcrypt.contains(&lower) {
            add(
                "SKIP",
                repo,
                "-",
                "a gcrypt vault (D50): it force-pushes on every sync".into(),
            );
            continue;
        }
        let live = match live_rulesets(p.gh, repo) {
            Ok(l) => l,
            Err(err) => {
                add("ERROR", repo, "-", format!("{err}; nothing written"));
                continue;
            }
        };
        for a in &p.aspects {
            match coverage(a, &live) {
                Coverage::Present {
                    id,
                    enforcement,
                    source_type,
                } => {
                    add(
                        "PRESENT",
                        repo,
                        &a.name,
                        format!("ruleset {id} ({source_type}), {enforcement}"),
                    );
                    if enforcement != "active" && p.evidence {
                        for ev in evidence(p.gh, repo, &e.default_branch, a) {
                            match ev {
                                Ok(d) => add("WOULD-BLOCK", repo, &a.name, d),
                                Err(d) => add("NO-EVIDENCE", repo, &a.name, d),
                            }
                        }
                    }
                }
                Coverage::Covered { by } => add(
                    "COVERED",
                    repo,
                    &a.name,
                    format!("already enforced by {by}"),
                ),
                Coverage::Missing => {
                    if p.evidence {
                        for ev in evidence(p.gh, repo, &e.default_branch, a) {
                            match ev {
                                Ok(d) => add("WOULD-BLOCK", repo, &a.name, d),
                                Err(d) => add("NO-EVIDENCE", repo, &a.name, d),
                            }
                        }
                    }
                    if !p.apply {
                        add(
                            "WOULD-ADD",
                            repo,
                            &a.name,
                            "missing; --apply adds it, disabled".into(),
                        );
                        continue;
                    }
                    // Re-read just before writing, so a ruleset added meanwhile is not duplicated.
                    match live_rulesets(p.gh, repo) {
                        Ok(now) if matches!(coverage(a, &now), Coverage::Missing) => {
                            match create(p.gh, repo, a) {
                                Ok(id) => {
                                    add("ADDED", repo, &a.name, format!("ruleset {id}, disabled"))
                                }
                                Err(err) => add("FAIL", repo, &a.name, err),
                            }
                        }
                        Ok(_) => add(
                            "PRESENT",
                            repo,
                            &a.name,
                            "added by someone else during this run; left alone".into(),
                        ),
                        Err(err) => add("ERROR", repo, &a.name, format!("{err}; not written")),
                    }
                }
            }
        }
    }
    rows
}

pub fn render(rows: &[Row]) -> String {
    let clean = |s: &str| s.replace(['\t', '\n', '\r'], " ");
    let mut s = String::from("status\trepo\taspect\tdetail\n");
    for r in rows {
        s.push_str(&format!(
            "{}\t{}\t{}\t{}\n",
            r.status,
            clean(&r.repo),
            clean(&r.aspect),
            clean(&r.detail)
        ));
    }
    s
}

pub fn summary(rows: &[Row], repos: usize) -> String {
    let mut by: BTreeMap<&str, usize> = BTreeMap::new();
    for r in rows {
        *by.entry(r.status).or_default() += 1;
    }
    let parts: Vec<String> = by.iter().map(|(k, n)| format!("{k}={n}")).collect();
    format!("estate: {repos} repositories; {}", parts.join(" "))
}

/// 2 when something could not be read or written, 1 when an aspect is missing, else 0.
pub fn exit_code(rows: &[Row]) -> i32 {
    if rows.iter().any(|r| matches!(r.status, "ERROR" | "FAIL")) {
        2
    } else if rows.iter().any(|r| r.status == "WOULD-ADD") {
        1
    } else {
        0
    }
}

/// `owner/name` → repository entry, refusing anything that is not a plain pair.
pub fn split_repo(s: &str) -> Result<(String, String), String> {
    match s.split_once('/') {
        Some((o, n)) if valid_segment(o) && valid_segment(n) => Ok((o.to_string(), n.to_string())),
        _ => Err(format!("not an owner/name pair: {s:?}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOFP: &str = r#"{"bypass_actors":[],"conditions":{"ref_name":{"exclude":["refs/heads/dependabot/**"],"include":["~ALL"]}},"enforcement":"disabled","name":"Aspect-AllBranches-NoForcePush","rules":[{"type":"non_fast_forward"}],"target":"branch"}"#;

    #[test]
    fn catalog_bodies_are_vetted() {
        let a = parse_aspect(NOFP, false).unwrap();
        assert_eq!(a.rules, BTreeSet::from(["non_fast_forward".to_string()]));
        let active = NOFP.replace("\"disabled\"", "\"active\"");
        assert!(parse_aspect(&active, false)
            .unwrap_err()
            .contains("disabled"));
        let bypass = NOFP.replace(
            "\"bypass_actors\":[]",
            r#""bypass_actors":[{"actor_id":5}]"#,
        );
        assert!(parse_aspect(&bypass, false).unwrap_err().contains("bypass"));
        let renamed = NOFP.replace("Aspect-AllBranches", "Floor-AllBranches");
        assert!(parse_aspect(&renamed, false).is_err());
    }

    #[test]
    fn the_shipped_catalog_loads() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../config/rulesets/aspects");
        let c = load_catalog(&dir).unwrap();
        assert!(c
            .iter()
            .any(|a| a.name == "Aspect-AllBranches-NoForcePush" && !a.optin));
        assert!(c
            .iter()
            .any(|a| a.name == "Aspect-AllBranches-Lockdown" && a.optin));
        assert!(c
            .iter()
            .all(|a| a.body.contains(r#""enforcement":"disabled""#)));
    }

    #[test]
    fn ref_patterns() {
        let d = "refs/heads/main";
        assert!(ref_matches("~ALL", "refs/heads/x", d));
        assert!(ref_matches("~DEFAULT_BRANCH", d, d));
        assert!(!ref_matches("~DEFAULT_BRANCH", "refs/heads/dev", d));
        assert!(ref_matches(
            "refs/heads/dependabot/**",
            "refs/heads/dependabot/cargo/serde-1.0",
            d
        ));
        assert!(!ref_matches(
            "refs/heads/dependabot/*",
            "refs/heads/dependabot/cargo/serde",
            d
        ));
        assert!(ref_matches(
            "refs/heads/dependabot/*",
            "refs/heads/dependabot/x",
            d
        ));
        assert!(ref_matches("refs/heads/rel-?", "refs/heads/rel-1", d));
        assert!(!ref_matches("refs/heads/main", "refs/heads/main2", d));
    }

    #[test]
    fn dependabot_is_out_of_scope_for_no_force_push() {
        let a = parse_aspect(NOFP, false).unwrap();
        assert!(!in_scope(
            &a,
            "refs/heads/dependabot/npm/x",
            "refs/heads/main"
        ));
        assert!(in_scope(&a, "refs/heads/claude/x", "refs/heads/main"));
    }

    fn live(
        name: &str,
        enf: &str,
        bypass: Option<usize>,
        include: &[&str],
        rules: &[&str],
    ) -> Live {
        Live {
            id: "1".into(),
            name: name.into(),
            source_type: "Repository".into(),
            target: "branch".into(),
            enforcement: enf.into(),
            bypass,
            include: include.iter().map(|s| s.to_string()).collect(),
            exclude: vec![],
            rules: rules.iter().map(|s| s.to_string()).collect(),
        }
    }

    #[test]
    fn coverage_needs_active_zero_bypass_and_breadth() {
        let a = parse_aspect(NOFP, false).unwrap();
        assert_eq!(coverage(&a, &[]), Coverage::Missing);
        // The default-branch floor does not cover all branches.
        assert_eq!(
            coverage(
                &a,
                &[live(
                    "Branch-Floor",
                    "active",
                    Some(0),
                    &["~DEFAULT_BRANCH"],
                    &["non_fast_forward"]
                )]
            ),
            Coverage::Missing
        );
        // A bypassable cover is not a cover.
        assert_eq!(
            coverage(
                &a,
                &[live(
                    "Rich",
                    "active",
                    Some(3),
                    &["~ALL"],
                    &["non_fast_forward"]
                )]
            ),
            Coverage::Missing
        );
        // Unreadable bypass list: not a cover.
        assert_eq!(
            coverage(
                &a,
                &[live(
                    "Rich",
                    "active",
                    None,
                    &["~ALL"],
                    &["non_fast_forward"]
                )]
            ),
            Coverage::Missing
        );
        assert_eq!(
            coverage(
                &a,
                &[live(
                    "Rich",
                    "disabled",
                    Some(0),
                    &["~ALL"],
                    &["non_fast_forward"]
                )]
            ),
            Coverage::Missing
        );
        assert_eq!(
            coverage(
                &a,
                &[live(
                    "Rich",
                    "active",
                    Some(0),
                    &["~ALL"],
                    &["non_fast_forward", "deletion"]
                )]
            ),
            Coverage::Covered { by: "Rich".into() }
        );
        assert!(matches!(
            coverage(
                &a,
                &[live(
                    "aspect-allbranches-noforcepush",
                    "disabled",
                    Some(0),
                    &["~ALL"],
                    &[]
                )]
            ),
            Coverage::Present { .. }
        ));
    }
}
