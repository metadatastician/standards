// SPDX-License-Identifier: MPL-2.0
//! Find git repositories under a set of roots and read their state.
//!
//! Read-only by construction: the scanner never fetches, never writes the
//! index (`GIT_OPTIONAL_LOCKS=0`) and switches off `core.fsmonitor`, which a
//! repository's own config could otherwise point at an arbitrary program.

use std::collections::BTreeSet;
use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::SystemTime;

use crate::remote::{self, Remote};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// An ordinary working tree with its own `.git` directory.
    Normal,
    /// A linked worktree (`git worktree add`): a second checkout sharing objects.
    Worktree,
    /// A submodule registered in the enclosing repository's `.gitmodules`.
    Submodule,
    /// A bare repository (no working tree).
    Bare,
}

#[derive(Debug, Clone)]
pub struct CruftDir {
    pub path: PathBuf,
    pub bytes: u64,
    /// `git check-ignore` says the directory is ignored, so it can be rebuilt.
    pub ignored: bool,
}

#[derive(Debug, Clone)]
pub struct Found {
    pub path: PathBuf,
    pub kind: Kind,
    /// The repository whose working tree contains this one, when it is not a
    /// registered submodule of it.
    pub nested_in: Option<PathBuf>,
    pub cruft: Vec<CruftDir>,
    submodule_paths: Vec<PathBuf>,
}

#[derive(Debug, Clone, Default)]
pub struct State {
    pub remotes: Vec<(String, Remote)>,
    pub dirty_entries: usize,
    pub unpushed_commits: usize,
    pub stashes: usize,
    pub branch: Option<String>,
    pub shallow: bool,
    pub sparse: bool,
    pub partial: bool,
    pub last_touched_days: Option<u64>,
    /// Reasons this repository could not be read completely.
    pub errors: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct Repo {
    pub found: Found,
    pub state: State,
}

pub struct Options {
    pub max_depth: usize,
    /// Directory names never descended into outside a repository.
    pub skip: BTreeSet<String>,
}

/// Directories that hold caches and toolchains rather than projects. They are
/// large and git clones inside them belong to the tool that made them.
pub const DEFAULT_SKIP: &[&str] = &[
    "node_modules",
    ".cache",
    ".cargo",
    ".rustup",
    ".npm",
    ".bun",
    ".deno",
    ".mix",
    ".hex",
    ".elan",
    ".opam",
    ".ghcup",
    ".stack",
    ".gradle",
    ".m2",
    ".Trash",
    "Trash",
    "$RECYCLE.BIN",
    "System Volume Information",
    "AppData",
];

impl Default for Options {
    fn default() -> Self {
        Options {
            max_depth: 6,
            skip: DEFAULT_SKIP.iter().map(|s| s.to_string()).collect(),
        }
    }
}

/// Build output and dependency caches, recognised only beside the file that
/// produces them so an ordinary directory called `target` or `deps` is left alone.
fn is_cruft(parent: &Path, name: &str) -> bool {
    let has = |f: &str| parent.join(f).is_file();
    match name {
        "node_modules" | ".lake" | "zig-cache" | ".zig-cache" | "dist-newstyle" | ".stack-work"
        | "__pycache__" | ".elixir_ls" | ".mypy_cache" | ".pytest_cache" => true,
        "target" => has("Cargo.toml"),
        "_build" => has("mix.exs") || has("dune-project") || has("rebar.config"),
        "deps" => has("mix.exs"),
        "zig-out" => has("build.zig"),
        _ => false,
    }
}

fn dir_size(root: &Path) -> u64 {
    let mut total = 0u64;
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        for e in entries.flatten() {
            let Ok(md) = fs::symlink_metadata(e.path()) else {
                continue;
            };
            if md.is_dir() {
                stack.push(e.path());
            } else {
                total = total.saturating_add(md.len());
            }
        }
    }
    total
}

fn read_gitmodules(repo: &Path) -> Vec<PathBuf> {
    let Ok(text) = fs::read_to_string(repo.join(".gitmodules")) else {
        return Vec::new();
    };
    text.lines()
        .filter_map(|l| {
            let l = l.trim();
            let rest = l.strip_prefix("path")?.trim_start();
            let v = rest.strip_prefix('=')?.trim();
            (!v.is_empty()).then(|| repo.join(v))
        })
        .collect()
}

fn gitfile_kind(gitfile: &Path) -> Kind {
    let text = fs::read_to_string(gitfile).unwrap_or_default();
    let target = text
        .trim()
        .strip_prefix("gitdir:")
        .unwrap_or("")
        .trim()
        .replace('\\', "/");
    if target.contains("/worktrees/") {
        Kind::Worktree
    } else if target.contains("/modules/") {
        Kind::Submodule
    } else {
        Kind::Normal
    }
}

fn is_bare(dir: &Path) -> bool {
    dir.join("HEAD").is_file()
        && dir.join("config").is_file()
        && dir.join("objects").is_dir()
        && dir.join("refs").is_dir()
}

struct Walker<'a> {
    opts: &'a Options,
    out: Vec<Found>,
    errors: Vec<(PathBuf, String)>,
}

impl Walker<'_> {
    fn walk(&mut self, dir: &Path, depth: usize, current: Option<usize>) {
        let mut current = current;
        let gitpath = dir.join(".git");
        if let Ok(md) = fs::symlink_metadata(&gitpath) {
            let mut kind = if md.is_file() {
                gitfile_kind(&gitpath)
            } else {
                Kind::Normal
            };
            let mut nested_in = None;
            if let Some(ci) = current {
                if self.out[ci].submodule_paths.iter().any(|p| p == dir) {
                    kind = Kind::Submodule;
                } else if kind != Kind::Submodule {
                    nested_in = Some(self.out[ci].path.clone());
                }
            }
            self.out.push(Found {
                path: dir.to_path_buf(),
                kind,
                nested_in,
                cruft: Vec::new(),
                submodule_paths: read_gitmodules(dir),
            });
            current = Some(self.out.len() - 1);
        } else if current.is_none() && is_bare(dir) {
            self.out.push(Found {
                path: dir.to_path_buf(),
                kind: Kind::Bare,
                nested_in: None,
                cruft: Vec::new(),
                submodule_paths: Vec::new(),
            });
            return;
        }

        if depth >= self.opts.max_depth {
            return;
        }
        let entries = match fs::read_dir(dir) {
            Ok(e) => e,
            Err(e) => {
                self.errors.push((dir.to_path_buf(), e.to_string()));
                return;
            }
        };
        let mut children: Vec<_> = entries.flatten().collect();
        children.sort_by_key(|e| e.file_name());
        for e in children {
            // file_type() does not follow symlinks, so a link to a directory is skipped.
            let Ok(ft) = e.file_type() else { continue };
            if !ft.is_dir() {
                continue;
            }
            let name = e.file_name().to_string_lossy().into_owned();
            if name == ".git" {
                continue;
            }
            let path = e.path();
            if let Some(ci) = current {
                if is_cruft(dir, &name) {
                    let bytes = dir_size(&path);
                    self.out[ci].cruft.push(CruftDir {
                        path,
                        bytes,
                        ignored: false,
                    });
                    continue;
                }
            }
            if self.opts.skip.contains(&name) {
                continue;
            }
            self.walk(&path, depth + 1, current);
        }
    }
}

/// Find repositories under `roots`. Unreadable directories are returned as
/// errors rather than silently dropped, so a report never looks more complete
/// than the scan was.
pub fn discover(roots: &[PathBuf], opts: &Options) -> (Vec<Found>, Vec<(PathBuf, String)>) {
    let mut w = Walker {
        opts,
        out: Vec::new(),
        errors: Vec::new(),
    };
    for root in roots {
        match fs::symlink_metadata(root) {
            Ok(md) if md.is_dir() => w.walk(root, 0, None),
            Ok(_) => w.errors.push((root.clone(), "not a directory".into())),
            Err(e) => w.errors.push((root.clone(), e.to_string())),
        }
    }
    (w.out, w.errors)
}

pub struct Git {
    pub bin: OsString,
}

pub struct Output {
    pub code: i32,
    pub stdout: String,
    pub stderr: String,
}

impl Git {
    pub fn run(&self, repo: &Path, args: &[&str]) -> Result<Output, String> {
        let out = Command::new(&self.bin)
            .args([
                "-c",
                "core.fsmonitor=false",
                "-c",
                "core.untrackedCache=false",
                "-C",
            ])
            .arg(repo)
            .args(args)
            .env("GIT_TERMINAL_PROMPT", "0")
            .env("GIT_OPTIONAL_LOCKS", "0")
            .env("GIT_PAGER", "cat")
            .env("LC_ALL", "C")
            .stdin(Stdio::null())
            .output()
            .map_err(|e| format!("cannot run git: {e}"))?;
        Ok(Output {
            code: out.status.code().unwrap_or(-1),
            stdout: String::from_utf8_lossy(&out.stdout).into_owned(),
            stderr: String::from_utf8_lossy(&out.stderr).into_owned(),
        })
    }

    /// Run, treating any non-zero exit as an error.
    fn ok(&self, repo: &Path, args: &[&str]) -> Result<String, String> {
        let o = self.run(repo, args)?;
        if o.code == 0 {
            Ok(o.stdout)
        } else {
            Err(explain(&args.join(" "), &o.stderr))
        }
    }

    /// Run a `git config` query, where exit 1 means "not set".
    fn config(&self, repo: &Path, args: &[&str]) -> Result<Option<String>, String> {
        let o = self.run(repo, args)?;
        match o.code {
            0 => Ok(Some(o.stdout)),
            1 => Ok(None),
            _ => Err(explain(&args.join(" "), &o.stderr)),
        }
    }
}

fn explain(what: &str, stderr: &str) -> String {
    if stderr.contains("dubious ownership") {
        return "git refuses this repository because another user owns it (safe.directory); \
                it was not scanned"
            .into();
    }
    let first = stderr.lines().next().unwrap_or("").trim();
    format!("git {what} failed: {first}")
}

fn keep<T>(r: Result<T, String>, errors: &mut Vec<String>) -> Option<T> {
    r.map_err(|e| errors.push(e)).ok()
}

fn count_lines(s: &str) -> usize {
    s.lines().filter(|l| !l.trim().is_empty()).count()
}

fn days_since(t: SystemTime) -> Option<u64> {
    SystemTime::now()
        .duration_since(t)
        .ok()
        .map(|d| d.as_secs() / 86_400)
}

/// Read one repository's remotes and local-only work.
pub fn inspect(found: Found, git: &Git) -> Repo {
    let mut st = State::default();
    let repo = found.path.clone();

    if let Some(Some(text)) = keep(
        git.config(&repo, &["config", "--get-regexp", r"^remote\..*\.url$"]),
        &mut st.errors,
    ) {
        for line in text.lines() {
            let Some((key, url)) = line.split_once(' ') else {
                continue;
            };
            let name = key
                .strip_prefix("remote.")
                .and_then(|k| k.strip_suffix(".url"))
                .unwrap_or(key)
                .to_string();
            st.remotes.push((name, remote::parse(url)));
        }
    }

    if let Some(Some(v)) = keep(
        git.config(&repo, &["config", "--get", "extensions.partialClone"]),
        &mut st.errors,
    ) {
        st.partial = !v.trim().is_empty();
    }
    if let Some(Some(v)) = keep(
        git.config(
            &repo,
            &["config", "--get-regexp", r"^remote\..*\.promisor$"],
        ),
        &mut st.errors,
    ) {
        st.partial |= v.lines().any(|l| l.trim_end().ends_with(" true"));
    }

    if let Some(gitdir) = keep(
        git.ok(&repo, &["rev-parse", "--absolute-git-dir"]),
        &mut st.errors,
    ) {
        let gitdir = PathBuf::from(gitdir.trim());
        st.last_touched_days = ["FETCH_HEAD", "HEAD", "index", "packed-refs"]
            .iter()
            .filter_map(|f| fs::metadata(gitdir.join(f)).and_then(|m| m.modified()).ok())
            .max()
            .and_then(days_since);
    }

    if let Some(v) = keep(
        git.ok(&repo, &["rev-parse", "--is-shallow-repository"]),
        &mut st.errors,
    ) {
        st.shallow = v.trim() == "true";
    }
    if let Some(v) = keep(
        git.ok(
            &repo,
            &["rev-list", "--count", "--branches", "--not", "--remotes"],
        ),
        &mut st.errors,
    ) {
        st.unpushed_commits = v.trim().parse().unwrap_or(0);
    }

    if found.kind != Kind::Bare {
        if let Some(Some(v)) = keep(
            git.config(&repo, &["config", "--bool", "core.sparseCheckout"]),
            &mut st.errors,
        ) {
            st.sparse = v.trim() == "true";
        }
        if let Some(v) = keep(
            git.ok(
                &repo,
                &["status", "--porcelain=v1", "--untracked-files=normal"],
            ),
            &mut st.errors,
        ) {
            st.dirty_entries = count_lines(&v);
        }
        if let Some(v) = keep(git.ok(&repo, &["stash", "list"]), &mut st.errors) {
            st.stashes = count_lines(&v);
        }
        if let Ok(o) = git.run(&repo, &["symbolic-ref", "--short", "-q", "HEAD"]) {
            if o.code == 0 {
                st.branch = Some(o.stdout.trim().to_string());
            }
        }
    }

    let mut found = found;
    for c in &mut found.cruft {
        let rel = c
            .path
            .strip_prefix(&repo)
            .unwrap_or(&c.path)
            .to_string_lossy()
            .into_owned();
        if let Ok(o) = git.run(&repo, &["check-ignore", "-q", "--", &rel]) {
            c.ignored = o.code == 0;
        }
    }

    // Keep the error list short and free of duplicates (one ownership refusal
    // makes every later call fail the same way).
    st.errors.dedup();
    Repo { found, state: st }
}
