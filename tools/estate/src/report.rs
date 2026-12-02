// SPDX-License-Identifier: MPL-2.0
//! Turn scanned repositories into findings.
//!
//! Every suggestion is printed, never run. Where a clone holds work that exists
//! nowhere else, that is reported first so nothing is moved or deleted before
//! it is saved.

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use crate::lookup::{Resolver, Upstream};
use crate::remote::{ssh_url, Remote, Transport};
use crate::scan::{Kind, Repo};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Severity {
    /// The scan could not finish this item; the report is incomplete.
    Error,
    /// A secret is exposed.
    Critical,
    /// Work exists only here: save it before moving or deleting anything.
    Protect,
    /// Something to put right.
    Act,
    /// Worth knowing; nothing is wrong.
    Note,
}

impl Severity {
    pub fn label(self) -> &'static str {
        match self {
            Severity::Error => "error",
            Severity::Critical => "critical",
            Severity::Protect => "protect",
            Severity::Act => "act",
            Severity::Note => "note",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Finding {
    pub severity: Severity,
    pub code: &'static str,
    pub path: String,
    pub detail: String,
    pub suggestion: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layout {
    /// `<root>/<name>`
    Flat,
    /// `<root>/<owner>/<name>`
    Owner,
}

pub struct Settings {
    pub expect: Option<(PathBuf, Layout)>,
    pub stale_days: u64,
    pub include_archived: bool,
    pub include_forks: bool,
}

/// Quote for a POSIX shell (also Git Bash on Windows).
pub fn sh(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}

fn show(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

fn human(bytes: u64) -> String {
    const U: [&str; 5] = ["B", "KiB", "MiB", "GiB", "TiB"];
    let mut v = bytes as f64;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 {
        format!("{bytes} B")
    } else {
        format!("{v:.1} {}", U[i])
    }
}

fn same_path(a: &Path, b: &Path) -> bool {
    let norm = |p: &Path| {
        std::path::absolute(p)
            .unwrap_or_else(|_| p.to_path_buf())
            .to_string_lossy()
            .replace('\\', "/")
            .trim_end_matches('/')
            .to_ascii_lowercase()
    };
    norm(a) == norm(b)
}

/// The remote that identifies a clone: `origin` if present, else the first
/// GitHub remote, else the first remote.
fn identity(remotes: &[(String, Remote)]) -> Option<&(String, Remote)> {
    remotes
        .iter()
        .find(|(n, _)| n == "origin")
        .or_else(|| remotes.iter().find(|(_, r)| r.is_github()))
        .or_else(|| remotes.first())
}

pub struct Report {
    pub findings: Vec<Finding>,
    pub scanned: usize,
    pub by_kind: BTreeMap<&'static str, usize>,
}

pub fn analyse(
    repos: &[Repo],
    walk_errors: &[(PathBuf, String)],
    resolver: &mut Resolver,
    s: &Settings,
) -> Report {
    let mut out: Vec<Finding> = Vec::new();
    let mut push = |severity, code, path: &str, detail: String, suggestion: String| {
        out.push(Finding {
            severity,
            code,
            path: path.to_string(),
            detail,
            suggestion,
        })
    };

    for (p, e) in walk_errors {
        push(
            Severity::Error,
            "SCAN-ERROR",
            &show(p),
            format!("could not read: {e}"),
            String::new(),
        );
    }

    // canonical lower-case full_name -> (display full_name, paths of primary clones)
    let mut seen: BTreeMap<String, (String, Vec<String>)> = BTreeMap::new();
    let mut by_kind: BTreeMap<&'static str, usize> = BTreeMap::new();

    for repo in repos {
        let path = show(&repo.found.path);
        let st = &repo.state;
        let kind = repo.found.kind;
        *by_kind
            .entry(match kind {
                Kind::Normal => "clone",
                Kind::Worktree => "worktree",
                Kind::Submodule => "submodule",
                Kind::Bare => "bare",
            })
            .or_default() += 1;

        for e in &st.errors {
            push(
                Severity::Error,
                "SCAN-ERROR",
                &path,
                e.clone(),
                String::new(),
            );
        }

        for (name, r) in &st.remotes {
            if r.has_credential {
                let fix = r
                    .github_slug()
                    .map(|(o, n)| {
                        format!(
                            "git -C {} remote set-url {} {}",
                            sh(&path),
                            name,
                            ssh_url(&format!("{o}/{n}"))
                        )
                    })
                    .unwrap_or_default();
                push(
                    Severity::Critical,
                    "TOKEN-IN-URL",
                    &path,
                    format!("remote {name} carries a credential ({}); treat the token as exposed and rotate it", r.masked),
                    fix,
                );
            }
        }

        let mut local = Vec::new();
        if st.dirty_entries > 0 {
            local.push(format!("{} uncommitted change(s)", st.dirty_entries));
        }
        if st.unpushed_commits > 0 {
            local.push(format!(
                "{} commit(s) on no fetched remote branch",
                st.unpushed_commits
            ));
        }
        if st.stashes > 0 {
            local.push(format!("{} stash(es)", st.stashes));
        }
        if !local.is_empty() {
            push(
                Severity::Protect,
                "LOCAL-WORK",
                &path,
                format!("{}; save before moving or deleting", local.join(", ")),
                format!("git -C {} status --short --branch", sh(&path)),
            );
        }

        if let Some(enclosing) = &repo.found.nested_in {
            push(
                Severity::Act,
                "NESTED",
                &path,
                format!(
                    "inside the working tree of {}, which does not register it as a submodule",
                    show(enclosing)
                ),
                String::new(),
            );
        }
        match kind {
            Kind::Worktree => push(
                Severity::Note,
                "WORKTREE",
                &path,
                "a linked worktree of another clone".into(),
                String::new(),
            ),
            Kind::Submodule => push(
                Severity::Note,
                "SUBMODULE",
                &path,
                "a registered submodule".into(),
                String::new(),
            ),
            Kind::Bare => push(
                Severity::Note,
                "BARE",
                &path,
                "a bare repository (no working tree)".into(),
                String::new(),
            ),
            Kind::Normal => {}
        }

        if st.shallow {
            push(
                Severity::Note,
                "SHALLOW",
                &path,
                "history is truncated (shallow clone)".into(),
                format!("git -C {} fetch --unshallow", sh(&path)),
            );
        }
        if st.partial {
            push(
                Severity::Note,
                "PARTIAL",
                &path,
                "a partial clone: some objects are fetched on demand".into(),
                String::new(),
            );
        }
        if st.sparse {
            push(
                Severity::Note,
                "SPARSE",
                &path,
                "a sparse checkout: not every file is in the working tree".into(),
                format!("git -C {} sparse-checkout disable", sh(&path)),
            );
        }
        if let Some(days) = st.last_touched_days {
            if days >= s.stale_days {
                push(
                    Severity::Note,
                    "STALE",
                    &path,
                    format!("not fetched or checked out for {days} days"),
                    String::new(),
                );
            }
        }

        let reclaim: u64 = repo
            .found
            .cruft
            .iter()
            .filter(|c| c.ignored)
            .map(|c| c.bytes)
            .sum();
        if reclaim > 0 {
            let dirs: Vec<String> = repo
                .found
                .cruft
                .iter()
                .filter(|c| c.ignored)
                .map(|c| {
                    c.path
                        .file_name()
                        .map(|n| n.to_string_lossy().into_owned())
                        .unwrap_or_default()
                })
                .collect::<BTreeSet<_>>()
                .into_iter()
                .collect();
            push(
                Severity::Note,
                "CRUFT",
                &path,
                format!(
                    "{} of ignored build output ({})",
                    human(reclaim),
                    dirs.join(", ")
                ),
                format!("git -C {} clean -ndX", sh(&path)),
            );
        }
        for c in repo
            .found
            .cruft
            .iter()
            .filter(|c| !c.ignored && c.bytes > 0)
        {
            push(
                Severity::Act,
                "CRUFT-NOT-IGNORED",
                &path,
                format!(
                    "{} in {} is build output that git does not ignore",
                    human(c.bytes),
                    show(&c.path)
                ),
                String::new(),
            );
        }

        let Some((rname, r)) = identity(&st.remotes) else {
            if kind != Kind::Submodule {
                push(
                    Severity::Protect,
                    "NO-REMOTE",
                    &path,
                    "no remote: this repository exists only on this machine".into(),
                    String::new(),
                );
            }
            continue;
        };

        if !r.is_github() {
            let detail = match r.transport {
                Transport::Local => format!("remote {rname} is a local path ({})", r.masked),
                _ => format!("remote {rname} is not on github.com ({})", r.masked),
            };
            push(Severity::Note, "NOT-GITHUB", &path, detail, String::new());
            continue;
        }
        let Some((owner, name)) = r.github_slug() else {
            push(
                Severity::Act,
                "BAD-REMOTE",
                &path,
                format!("remote {rname} is not a usable owner/name ({})", r.masked),
                String::new(),
            );
            continue;
        };

        if matches!(r.transport, Transport::Https | Transport::Http) && !r.has_credential {
            push(
                Severity::Act,
                "HTTPS-REMOTE",
                &path,
                format!("remote {rname} uses HTTPS; the remote-URL policy requires SSH"),
                format!(
                    "git -C {} remote set-url {} {}",
                    sh(&path),
                    rname,
                    ssh_url(&format!("{owner}/{name}"))
                ),
            );
        }

        let canonical = match resolver.resolve(&owner, &name) {
            Upstream::Found(e) => {
                if !e.full_name.eq_ignore_ascii_case(&format!("{owner}/{name}")) {
                    push(
                        Severity::Act,
                        "MOVED",
                        &path,
                        format!(
                            "remote {rname} points at {owner}/{name}; GitHub now serves it as {}",
                            e.full_name
                        ),
                        format!(
                            "git -C {} remote set-url {} {}",
                            sh(&path),
                            rname,
                            ssh_url(&e.full_name)
                        ),
                    );
                }
                if e.archived {
                    push(
                        Severity::Note,
                        "ARCHIVED",
                        &path,
                        format!("{} is archived on GitHub", e.full_name),
                        String::new(),
                    );
                }
                Some(e.full_name)
            }
            Upstream::NotFound => {
                push(
                    Severity::Act,
                    "GONE",
                    &path,
                    format!("GitHub has no {owner}/{name}: deleted, or not visible to this login"),
                    String::new(),
                );
                None
            }
            Upstream::ProbablyMoved(others) => {
                push(
                    Severity::Act,
                    "PROBABLY-MOVED",
                    &path,
                    format!(
                        "{owner}/{name} is not in the manifest, but {} is",
                        others.join(", ")
                    ),
                    String::new(),
                );
                None
            }
            Upstream::Unknown => {
                push(
                    Severity::Note,
                    "UNKNOWN",
                    &path,
                    format!("{owner}/{name} is not in the manifest"),
                    String::new(),
                );
                Some(format!("{owner}/{name}"))
            }
            Upstream::Failed(e) => {
                push(
                    Severity::Error,
                    "LOOKUP-FAILED",
                    &path,
                    format!("could not ask GitHub about {owner}/{name}: {e}"),
                    String::new(),
                );
                Some(format!("{owner}/{name}"))
            }
        };

        let Some(full) = canonical else { continue };
        if matches!(kind, Kind::Normal | Kind::Bare) {
            let entry = seen
                .entry(full.to_ascii_lowercase())
                .or_insert_with(|| (full.clone(), Vec::new()));
            entry.1.push(path.clone());

            if let Some((root, layout)) = &s.expect {
                let (o, n) = full.split_once('/').unwrap_or(("", &full));
                let want = match layout {
                    Layout::Flat => root.join(n),
                    Layout::Owner => root.join(o).join(n),
                };
                if !same_path(&repo.found.path, &want) {
                    push(
                        Severity::Act,
                        "MISPLACED",
                        &path,
                        format!("{full} belongs at {}", show(&want)),
                        String::new(),
                    );
                }
            }
        }
    }

    for (full, paths) in seen.values() {
        if paths.len() > 1 {
            for p in paths {
                let others: Vec<&str> = paths
                    .iter()
                    .filter(|q| *q != p)
                    .map(String::as_str)
                    .collect();
                push(
                    Severity::Act,
                    "DUPLICATE",
                    p,
                    format!("another clone of {full} is at {}", others.join(", ")),
                    String::new(),
                );
            }
        }
    }

    if let Some(m) = &resolver.manifest {
        for (key, e) in &m.entries {
            if seen.contains_key(key)
                || (e.archived && !s.include_archived)
                || (e.fork && !s.include_forks)
            {
                continue;
            }
            let suggestion = match &s.expect {
                Some((root, layout)) => {
                    let (o, n) = e.full_name.split_once('/').unwrap_or(("", &e.full_name));
                    let dest = match layout {
                        Layout::Flat => root.join(n),
                        Layout::Owner => root.join(o).join(n),
                    };
                    format!("git clone {} {}", ssh_url(&e.full_name), sh(&show(&dest)))
                }
                None => format!("git clone {}", ssh_url(&e.full_name)),
            };
            push(
                Severity::Act,
                "MISSING",
                "-",
                format!(
                    "{} is on GitHub but has no clone under the scanned roots",
                    e.full_name
                ),
                suggestion,
            );
        }
    }

    out.sort_by(|a, b| (a.severity, &a.path, a.code).cmp(&(b.severity, &b.path, b.code)));
    Report {
        findings: out,
        scanned: repos.len(),
        by_kind,
    }
}

fn clean(s: &str) -> String {
    s.replace(['\t', '\n', '\r'], " ")
}

pub fn render_tsv(r: &Report) -> String {
    let mut s = String::from("severity\tcode\tpath\tdetail\tsuggestion\n");
    for f in &r.findings {
        s.push_str(&format!(
            "{}\t{}\t{}\t{}\t{}\n",
            f.severity.label(),
            f.code,
            clean(&f.path),
            clean(&f.detail),
            clean(&f.suggestion)
        ));
    }
    s
}

fn json_str(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 2);
    o.push('"');
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\n' => o.push_str("\\n"),
            '\r' => o.push_str("\\r"),
            '\t' => o.push_str("\\t"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

pub fn render_json(r: &Report) -> String {
    let rows: Vec<String> = r
        .findings
        .iter()
        .map(|f| {
            format!(
                "{{\"severity\":{},\"code\":{},\"path\":{},\"detail\":{},\"suggestion\":{}}}",
                json_str(f.severity.label()),
                json_str(f.code),
                json_str(&f.path),
                json_str(&f.detail),
                json_str(&f.suggestion)
            )
        })
        .collect();
    format!("[{}]\n", rows.join(","))
}

pub fn summary(r: &Report, roots: usize) -> String {
    let kinds: Vec<String> = r
        .by_kind
        .iter()
        .map(|(k, n)| format!("{n} {k}{}", if *n == 1 { "" } else { "s" }))
        .collect();
    let mut codes: BTreeMap<&str, usize> = BTreeMap::new();
    for f in &r.findings {
        *codes.entry(f.code).or_default() += 1;
    }
    let codes: Vec<String> = codes.iter().map(|(c, n)| format!("{c}={n}")).collect();
    format!(
        "estate: scanned {} repositories ({}) under {roots} root(s); {} finding(s){}{}",
        r.scanned,
        if kinds.is_empty() {
            "none".into()
        } else {
            kinds.join(", ")
        },
        r.findings.len(),
        if codes.is_empty() { "" } else { ": " },
        codes.join(" ")
    )
}

/// 2 when the report is incomplete, 1 when something needs action, else 0.
pub fn exit_code(r: &Report) -> i32 {
    if r.findings.iter().any(|f| f.severity == Severity::Error) {
        2
    } else if r
        .findings
        .iter()
        .any(|f| matches!(f.severity, Severity::Critical | Severity::Act))
    {
        1
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shell_quoting() {
        assert_eq!(sh("plain"), "'plain'");
        assert_eq!(sh("it's"), r"'it'\''s'");
    }

    #[test]
    fn json_escaping() {
        assert_eq!(json_str("a\"b\\c\n\u{1}"), r#""a\"b\\c\n\u0001""#);
    }

    #[test]
    fn sizes() {
        assert_eq!(human(10), "10 B");
        assert_eq!(human(2048), "2.0 KiB");
        assert_eq!(human(3 * 1024 * 1024 * 1024), "3.0 GiB");
    }

    #[test]
    fn tsv_cells_cannot_break_rows() {
        let r = Report {
            findings: vec![Finding {
                severity: Severity::Note,
                code: "X",
                path: "a\tb".into(),
                detail: "line1\nline2".into(),
                suggestion: String::new(),
            }],
            scanned: 1,
            by_kind: BTreeMap::new(),
        };
        assert_eq!(render_tsv(&r).lines().count(), 2);
    }
}
