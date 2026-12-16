// SPDX-License-Identifier: MPL-2.0
//! What GitHub says about a repository: through `gh api` (REST only), or
//! from a manifest file written earlier, for machines without a `gh` login.

use std::collections::{BTreeMap, HashMap};
use std::ffi::OsString;
use std::process::{Command, Stdio};

use crate::remote::valid_segment;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    /// `owner/name` as GitHub spells it now.
    pub full_name: String,
    pub archived: bool,
    pub fork: bool,
    pub visibility: String,
    pub default_branch: String,
    pub pushed_at: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Upstream {
    Found(Entry),
    /// GitHub answered 404: deleted, or not visible to this login.
    NotFound,
    /// Offline, not in the manifest, but the manifest has the same name under
    /// other owners.
    ProbablyMoved(Vec<String>),
    /// Offline and not in the manifest.
    Unknown,
    /// The lookup itself failed (network, rate limit, auth).
    Failed(String),
}

pub const MANIFEST_HEADER: &str = "# estate clones manifest v1";
pub const MANIFEST_COLUMNS: &str =
    "# columns: full_name archived fork visibility default_branch pushed_at";

const JQ_ROW: &str = r#"[.full_name, (.archived|tostring), (.fork|tostring), (.visibility // ""), (.default_branch // ""), (.pushed_at // "")] | @tsv"#;

fn parse_row(line: &str) -> Result<Entry, String> {
    let f: Vec<&str> = line.split('\t').collect();
    if f.len() != 6 {
        return Err(format!(
            "expected 6 tab-separated fields, found {}: {line:?}",
            f.len()
        ));
    }
    let full_name = f[0].to_string();
    match full_name.split_once('/') {
        Some((o, n)) if valid_segment(o) && valid_segment(n) => {}
        _ => return Err(format!("not an owner/name pair: {full_name:?}")),
    }
    let flag = |s: &str| match s {
        "true" => Ok(true),
        "false" => Ok(false),
        _ => Err(format!("expected true or false, found {s:?}")),
    };
    Ok(Entry {
        full_name,
        archived: flag(f[1])?,
        fork: flag(f[2])?,
        visibility: f[3].to_string(),
        default_branch: f[4].to_string(),
        pushed_at: f[5].to_string(),
    })
}

pub fn format_row(e: &Entry) -> String {
    format!(
        "{}\t{}\t{}\t{}\t{}\t{}",
        e.full_name, e.archived, e.fork, e.visibility, e.default_branch, e.pushed_at
    )
}

#[derive(Debug, Default)]
pub struct Manifest {
    /// Keyed by lower-cased `owner/name`: GitHub names are case-insensitive.
    pub entries: BTreeMap<String, Entry>,
    by_name: HashMap<String, Vec<String>>,
}

impl Manifest {
    /// Parse a manifest, refusing the whole file on any malformed row: a
    /// half-read manifest would report real repositories as missing.
    pub fn parse(text: &str) -> Result<Manifest, String> {
        let mut lines = text.lines();
        if lines.next().map(str::trim_end) != Some(MANIFEST_HEADER) {
            return Err(format!(
                "not a manifest: the first line must be {MANIFEST_HEADER:?}"
            ));
        }
        let mut m = Manifest::default();
        for (i, line) in lines.enumerate() {
            if line.trim().is_empty() || line.starts_with('#') {
                continue;
            }
            let e = parse_row(line).map_err(|err| format!("manifest line {}: {err}", i + 2))?;
            m.insert(e);
        }
        Ok(m)
    }

    pub fn insert(&mut self, e: Entry) {
        let key = e.full_name.to_ascii_lowercase();
        let name = key
            .split_once('/')
            .map(|(_, n)| n.to_string())
            .unwrap_or_default();
        self.by_name
            .entry(name)
            .or_default()
            .push(e.full_name.clone());
        self.entries.insert(key, e);
    }

    pub fn get(&self, owner: &str, name: &str) -> Option<&Entry> {
        self.entries
            .get(&format!("{owner}/{name}").to_ascii_lowercase())
    }

    /// Other owners holding a repository of this name.
    pub fn same_name(&self, name: &str) -> Vec<String> {
        self.by_name
            .get(&name.to_ascii_lowercase())
            .cloned()
            .unwrap_or_default()
    }

    pub fn render(&self) -> String {
        let mut s = format!("{MANIFEST_HEADER}\n{MANIFEST_COLUMNS}\n");
        for e in self.entries.values() {
            s.push_str(&format_row(e));
            s.push('\n');
        }
        s
    }
}

pub struct Gh {
    pub bin: OsString,
}

impl Gh {
    fn api(&self, args: &[&str]) -> Result<String, (bool, String)> {
        self.api_with(args, None)
    }

    /// `gh api ARGS`, with the error as text.
    pub fn api_text(&self, args: &[&str]) -> Result<String, String> {
        self.api(args).map_err(|(_, e)| e)
    }

    /// `gh api ARGS` with `input` on stdin (for `--input -`).
    pub fn api_input(&self, args: &[&str], input: &str) -> Result<String, String> {
        self.api_with(args, Some(input)).map_err(|(_, e)| e)
    }

    fn api_with(&self, args: &[&str], input: Option<&str>) -> Result<String, (bool, String)> {
        use std::io::Write;
        let mut child = Command::new(&self.bin)
            .arg("api")
            .args(args)
            .env("GH_PROMPT_DISABLED", "1")
            .env("NO_COLOR", "1")
            .stdin(if input.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| (false, format!("cannot run gh: {e}")))?;
        if let (Some(text), Some(mut stdin)) = (input, child.stdin.take()) {
            stdin
                .write_all(text.as_bytes())
                .map_err(|e| (false, format!("cannot write to gh: {e}")))?;
        }
        let out = child
            .wait_with_output()
            .map_err(|e| (false, format!("cannot run gh: {e}")))?;
        if out.status.success() {
            return Ok(String::from_utf8_lossy(&out.stdout).into_owned());
        }
        let err = String::from_utf8_lossy(&out.stderr).into_owned();
        let not_found = err.contains("HTTP 404");
        let first = err
            .lines()
            .find(|l| !l.trim().is_empty())
            .unwrap_or("")
            .trim()
            .to_string();
        Err((not_found, first))
    }

    /// Look one repository up. `gh api` follows GitHub's redirect for a
    /// renamed or transferred repository, so `full_name` is the current one.
    pub fn repo(&self, owner: &str, name: &str) -> Upstream {
        if !valid_segment(owner) || !valid_segment(name) {
            return Upstream::Failed("owner or name is not a valid GitHub name".into());
        }
        match self.api(&[&format!("repos/{owner}/{name}"), "--jq", JQ_ROW]) {
            Ok(text) => match parse_row(text.trim_end_matches(['\n', '\r'])) {
                Ok(e) => Upstream::Found(e),
                Err(e) => Upstream::Failed(format!("unexpected answer from gh: {e}")),
            },
            Err((true, _)) => Upstream::NotFound,
            Err((false, msg)) => Upstream::Failed(msg),
        }
    }

    /// List every repository an owner has, failing closed: any failed page
    /// fails the whole listing.
    pub fn list_owner(&self, owner: &str, me: &str) -> Result<Vec<Entry>, String> {
        if !valid_segment(owner) {
            return Err(format!("not a valid GitHub owner: {owner:?}"));
        }
        let kind = self
            .api(&[&format!("users/{owner}"), "--jq", ".type"])
            .map_err(|(_, e)| format!("cannot read owner {owner}: {e}"))?;
        let endpoint = match kind.trim() {
            "Organization" => format!("orgs/{owner}/repos?type=all&per_page=100"),
            "User" if owner.eq_ignore_ascii_case(me) => {
                "user/repos?affiliation=owner&per_page=100".to_string()
            }
            "User" => format!("users/{owner}/repos?type=owner&per_page=100"),
            other => return Err(format!("owner {owner} has unexpected type {other:?}")),
        };
        let text = self
            .api(&["--paginate", &endpoint, "--jq", &format!(".[] | {JQ_ROW}")])
            .map_err(|(_, e)| format!("cannot list repositories of {owner}: {e}"))?;
        let mut rows = Vec::new();
        for line in text.lines().filter(|l| !l.trim().is_empty()) {
            let e = parse_row(line)?;
            let row_owner = e.full_name.split_once('/').map(|(o, _)| o).unwrap_or("");
            if !row_owner.eq_ignore_ascii_case(owner) {
                return Err(format!("listing for {owner} returned {}", e.full_name));
            }
            rows.push(e);
        }
        Ok(rows)
    }

    pub fn login(&self) -> Result<String, String> {
        self.api(&["user", "--jq", ".login"])
            .map(|s| s.trim().to_string())
            .map_err(|(_, e)| format!("cannot read the gh login: {e}"))
    }
}

/// Resolves repositories from the manifest first, then (when online) from
/// GitHub, asking GitHub at most once per repository.
pub struct Resolver {
    pub manifest: Option<Manifest>,
    pub gh: Option<Gh>,
    cache: HashMap<String, Upstream>,
}

impl Resolver {
    pub fn new(manifest: Option<Manifest>, gh: Option<Gh>) -> Self {
        Resolver {
            manifest,
            gh,
            cache: HashMap::new(),
        }
    }

    pub fn resolve(&mut self, owner: &str, name: &str) -> Upstream {
        let key = format!("{owner}/{name}").to_ascii_lowercase();
        if let Some(u) = self.cache.get(&key) {
            return u.clone();
        }
        let u = self.resolve_uncached(owner, name);
        self.cache.insert(key, u.clone());
        u
    }

    fn resolve_uncached(&self, owner: &str, name: &str) -> Upstream {
        if let Some(e) = self.manifest.as_ref().and_then(|m| m.get(owner, name)) {
            return Upstream::Found(e.clone());
        }
        if let Some(gh) = &self.gh {
            return gh.repo(owner, name);
        }
        let others = self
            .manifest
            .as_ref()
            .map(|m| m.same_name(name))
            .unwrap_or_default();
        if others.is_empty() {
            Upstream::Unknown
        } else {
            Upstream::ProbablyMoved(others)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn e(full: &str) -> Entry {
        Entry {
            full_name: full.into(),
            archived: false,
            fork: false,
            visibility: "public".into(),
            default_branch: "main".into(),
            pushed_at: "2026-11-01T00:00:00Z".into(),
        }
    }

    #[test]
    fn manifest_round_trips() {
        let mut m = Manifest::default();
        m.insert(e("hyperpolymath/echidna"));
        m.insert(e("metadatastician/standards"));
        let back = Manifest::parse(&m.render()).unwrap();
        assert_eq!(back.entries, m.entries);
    }

    #[test]
    fn manifest_is_case_insensitive() {
        let mut m = Manifest::default();
        m.insert(e("Hyperpolymath/Echidna"));
        assert!(m.get("hyperpolymath", "echidna").is_some());
    }

    #[test]
    fn malformed_manifest_is_refused_whole() {
        let text = format!("{MANIFEST_HEADER}\na/b\ttrue\tfalse\tpublic\tmain\tx\nbroken line\n");
        assert!(Manifest::parse(&text).unwrap_err().contains("line 3"));
        assert!(Manifest::parse("a/b\tfalse").is_err());
        let bad = format!("{MANIFEST_HEADER}\n../x\tfalse\tfalse\tpublic\tmain\tx\n");
        assert!(Manifest::parse(&bad).is_err());
        let badflag = format!("{MANIFEST_HEADER}\na/b\tyes\tfalse\tpublic\tmain\tx\n");
        assert!(Manifest::parse(&badflag).is_err());
    }

    #[test]
    fn offline_resolution_suggests_moves_by_name() {
        let mut m = Manifest::default();
        m.insert(e("metadatastician/common-signal"));
        let mut r = Resolver::new(Some(m), None);
        assert!(matches!(
            r.resolve("metadatastician", "common-signal"),
            Upstream::Found(_)
        ));
        assert_eq!(
            r.resolve("hyperpolymath", "common-signal"),
            Upstream::ProbablyMoved(vec!["metadatastician/common-signal".into()])
        );
        assert_eq!(r.resolve("someone", "else"), Upstream::Unknown);
    }
}
