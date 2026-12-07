// SPDX-License-Identifier: MPL-2.0
//! End-to-end tests: real git repositories in a temporary tree, and a stand-in
//! `gh` that answers from files and logs every call it receives.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::atomic::{AtomicUsize, Ordering};

static COUNTER: AtomicUsize = AtomicUsize::new(0);

struct Sandbox {
    dir: PathBuf,
}

impl Sandbox {
    fn new(tag: &str) -> Sandbox {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir =
            std::env::temp_dir().join(format!("estate-test-{}-{tag}-{n}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("root")).unwrap();
        fs::create_dir_all(dir.join("stub")).unwrap();
        fs::create_dir_all(dir.join("remotes")).unwrap();
        let gh = dir.join("gh");
        fs::write(
            &gh,
            r#"#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG"
shift
[ "$1" = "--paginate" ] && shift
key=$(printf '%s' "$1" | sed 's#[/?&=]#_#g')
if [ -f "$STUB_DIR/$key.out" ]; then cat "$STUB_DIR/$key.out"; exit 0; fi
if [ -f "$STUB_DIR/$key.err" ]; then cat "$STUB_DIR/$key.err" >&2; exit 1; fi
echo "gh: Not Found (HTTP 404)" >&2
exit 1
"#,
        )
        .unwrap();
        fs::set_permissions(&gh, fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(dir.join("gh.log"), "").unwrap();
        Sandbox { dir }
    }

    fn root(&self) -> PathBuf {
        self.dir.join("root")
    }

    /// Make `gh api <path>` answer with `body` (one TSV row per repository).
    fn answer(&self, api_path: &str, body: &str) {
        let key: String = api_path
            .chars()
            .map(|c| if "/?&=".contains(c) { '_' } else { c })
            .collect();
        fs::write(self.dir.join("stub").join(format!("{key}.out")), body).unwrap();
    }

    fn refuse(&self, api_path: &str, message: &str) {
        let key: String = api_path
            .chars()
            .map(|c| if "/?&=".contains(c) { '_' } else { c })
            .collect();
        fs::write(self.dir.join("stub").join(format!("{key}.err")), message).unwrap();
    }

    fn gh_log(&self) -> String {
        fs::read_to_string(self.dir.join("gh.log")).unwrap()
    }

    fn estate(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_estate"))
            .args(args)
            .env("ESTATE_GH", self.dir.join("gh"))
            .env("STUB_LOG", self.dir.join("gh.log"))
            .env("STUB_DIR", self.dir.join("stub"))
            .output()
            .unwrap()
    }

    /// A clone at `root/<rel>` whose `origin` is `url`, with its branch pushed
    /// (so it has no unpushed commits) unless `push` is false.
    fn clone_at(&self, rel: &str, url: &str, push: bool) -> PathBuf {
        let p = self.root().join(rel);
        fs::create_dir_all(&p).unwrap();
        git(&p, &["init", "-q"]);
        fs::write(p.join("README"), rel).unwrap();
        git(&p, &["add", "README"]);
        git(&p, &["commit", "-q", "-m", "init"]);
        if push {
            let bare = self
                .dir
                .join("remotes")
                .join(format!("{}.git", rel.replace('/', "_")));
            git(&self.dir, &["init", "-q", "--bare", bare.to_str().unwrap()]);
            git(&p, &["remote", "add", "origin", bare.to_str().unwrap()]);
            git(&p, &["push", "-q", "origin", "HEAD:refs/heads/main"]);
            git(&p, &["fetch", "-q", "origin"]);
            git(&p, &["remote", "set-url", "origin", url]);
        } else if !url.is_empty() {
            git(&p, &["remote", "add", "origin", url]);
        }
        p
    }
}

impl Drop for Sandbox {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

// Builds a credential-shaped URL at run time, so the source holds no literal
// that a secret scanner reads as a basic-auth string or token.
fn fixture_url(user: &str, prefix: &str, rest: &str, host_path: &str) -> String {
    let token = [prefix, rest].join("_");
    let userinfo = if user.is_empty() {
        token
    } else {
        [user, token.as_str()].join(":")
    };
    ["https://", userinfo.as_str(), "@", host_path].concat()
}

fn git(dir: &Path, args: &[&str]) {
    let out = Command::new("git")
        .args([
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@example.invalid",
            "-c",
            "commit.gpgsign=false",
            "-c",
            "init.defaultBranch=main",
            "-c",
            "protocol.file.allow=always",
        ])
        .arg("-C")
        .arg(dir)
        .args(args)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "git {args:?} failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
}

fn row(repo: &str) -> String {
    format!("{repo}\tfalse\tfalse\tpublic\tmain\t2026-11-01T00:00:00Z\n")
}

/// Rows of the TSV report as (code, path, detail, suggestion).
fn rows(out: &Output) -> Vec<(String, String, String, String)> {
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .skip(1)
        .map(|l| {
            let f: Vec<&str> = l.split('\t').collect();
            (
                f[1].into(),
                f[2].into(),
                f[3].into(),
                f.get(4).copied().unwrap_or("").into(),
            )
        })
        .collect()
}

fn has(rs: &[(String, String, String, String)], code: &str, path_end: &str) -> bool {
    rs.iter()
        .any(|(c, p, _, _)| c == code && p.ends_with(path_end))
}

fn row_for<'a>(
    rs: &'a [(String, String, String, String)],
    code: &str,
    path_end: &str,
) -> &'a (String, String, String, String) {
    rs.iter()
        .find(|(c, p, _, _)| c == code && p.ends_with(path_end))
        .unwrap_or_else(|| panic!("no {code} row for {path_end} in {rs:#?}"))
}

#[test]
fn reports_each_kind_of_problem() {
    let s = Sandbox::new("kinds");
    for r in [
        "me/clean",
        "me/dirty",
        "me/ahead",
        "me/https",
        "me/dup",
        "me/rust",
        "me/parent",
    ] {
        s.answer(&format!("repos/{r}"), &row(r));
    }
    s.answer("repos/me/oldname", &row("neworg/newname"));

    s.clone_at("clean", "git@github.com:me/clean.git", true);
    let dirty = s.clone_at("dirty", "git@github.com:me/dirty.git", true);
    fs::write(dirty.join("new-file"), "x").unwrap();
    let ahead = s.clone_at("ahead", "git@github.com:me/ahead.git", true);
    fs::write(ahead.join("more"), "x").unwrap();
    git(&ahead, &["add", "more"]);
    git(&ahead, &["commit", "-q", "-m", "more"]);
    // Built at run time so secret scanners do not read the fixture as a credential.
    let userinfo = ["x-access-token", "gho_SECRETVALUE"].join(":");
    s.clone_at(
        "token",
        &format!("https://{userinfo}@github.com/me/token.git"),
        true,
    );
    s.clone_at("https", "https://github.com/me/https.git", true);
    s.clone_at("old", "git@github.com:me/oldname.git", true);
    s.clone_at("gone", "git@github.com:me/gone.git", true);
    s.clone_at("dup1", "git@github.com:me/dup.git", true);
    s.clone_at("elsewhere/dup2", "https://github.com/me/dup", true);
    let parent = s.clone_at("parent", "git@github.com:me/parent.git", true);
    s.clone_at("parent/inner", "", false);
    s.clone_at("parent/vendored", "", false);
    fs::write(
        parent.join(".gitmodules"),
        "[submodule \"v\"]\n\tpath = vendored\n\turl = ../v\n",
    )
    .unwrap();
    let rust = s.clone_at("rust", "git@github.com:me/rust.git", true);
    fs::write(rust.join("Cargo.toml"), "[package]\n").unwrap();
    fs::write(rust.join(".gitignore"), "target/\n").unwrap();
    fs::create_dir_all(rust.join("target/debug")).unwrap();
    fs::write(rust.join("target/debug/big"), vec![0u8; 4096]).unwrap();
    fs::create_dir_all(rust.join("node_modules/x")).unwrap();
    fs::write(rust.join("node_modules/x/index.js"), "x").unwrap();
    s.clone_at("lonely", "", false);

    let out = s.estate(&["clones", "scan", s.root().to_str().unwrap()]);
    let text = String::from_utf8_lossy(&out.stdout);
    let rs = rows(&out);

    assert!(
        !text.contains("SECRETVALUE"),
        "the token leaked into the report:\n{text}"
    );
    assert!(!String::from_utf8_lossy(&out.stderr).contains("SECRETVALUE"));
    let tok = row_for(&rs, "TOKEN-IN-URL", "/token");
    assert!(tok.3.contains("git@github.com:me/token.git"), "{tok:?}");

    assert!(has(&rs, "LOCAL-WORK", "/dirty"));
    assert!(row_for(&rs, "LOCAL-WORK", "/ahead")
        .2
        .contains("1 commit(s) on no fetched remote branch"));
    assert!(!has(&rs, "LOCAL-WORK", "/clean"));

    assert!(has(&rs, "HTTPS-REMOTE", "/https"));
    let moved = row_for(&rs, "MOVED", "/old");
    assert!(moved.2.contains("neworg/newname"));
    assert!(moved
        .3
        .contains("remote set-url origin git@github.com:neworg/newname.git"));
    assert!(has(&rs, "GONE", "/gone"));

    assert!(row_for(&rs, "DUPLICATE", "/dup1")
        .2
        .contains("elsewhere/dup2"));
    assert!(has(&rs, "DUPLICATE", "/elsewhere/dup2"));

    assert!(row_for(&rs, "NESTED", "/parent/inner")
        .2
        .contains("/parent"));
    assert!(has(&rs, "SUBMODULE", "/parent/vendored"));
    assert!(!has(&rs, "NESTED", "/parent/vendored"));
    // A submodule without a remote is the enclosing repository's business.
    assert!(!has(&rs, "NO-REMOTE", "/parent/vendored"));

    assert!(row_for(&rs, "CRUFT", "/rust").2.contains("4.0 KiB"));
    assert!(row_for(&rs, "CRUFT-NOT-IGNORED", "/rust")
        .2
        .contains("node_modules"));
    assert!(has(&rs, "NO-REMOTE", "/lonely"));

    // Nothing is reported about the clean clone at all.
    assert!(
        !rs.iter().any(|(_, p, _, _)| p.ends_with("/clean")),
        "{rs:#?}"
    );
    assert_eq!(out.status.code(), Some(1));

    // One lookup per repository, even for the two duplicate clones.
    assert_eq!(
        s.gh_log().matches("repos/me/dup ").count(),
        1,
        "{}",
        s.gh_log()
    );
}

#[test]
fn a_clean_tree_exits_zero() {
    let s = Sandbox::new("clean");
    s.answer("repos/me/a", &row("me/a"));
    s.clone_at("a", "git@github.com:me/a.git", true);
    let out = s.estate(&["clones", "scan", s.root().to_str().unwrap()]);
    assert_eq!(
        rows(&out),
        vec![],
        "{}",
        String::from_utf8_lossy(&out.stdout)
    );
    assert_eq!(out.status.code(), Some(0));
    assert!(String::from_utf8_lossy(&out.stderr).contains("scanned 1 repositories (1 clone)"));
}

#[test]
fn a_repository_config_cannot_make_the_scan_run_a_program() {
    let s = Sandbox::new("fsmonitor");
    s.answer("repos/me/trap", &row("me/trap"));
    let repo = s.clone_at("trap", "git@github.com:me/trap.git", true);
    let marker = s.dir.join("PWNED");
    let hook = s.dir.join("hook.sh");
    fs::write(&hook, format!("#!/bin/sh\ntouch '{}'\n", marker.display())).unwrap();
    fs::set_permissions(&hook, fs::Permissions::from_mode(0o755)).unwrap();
    git(&repo, &["config", "core.fsmonitor", hook.to_str().unwrap()]);

    // Control: plain git status does run the hook, so the check below means something.
    git(&repo, &["status", "--porcelain"]);
    assert!(
        marker.exists(),
        "control failed: git status did not run core.fsmonitor here"
    );
    fs::remove_file(&marker).unwrap();

    s.estate(&["clones", "scan", s.root().to_str().unwrap()]);
    assert!(
        !marker.exists(),
        "the scan ran the repository's core.fsmonitor program"
    );
}

#[test]
fn a_failed_lookup_makes_the_report_incomplete() {
    let s = Sandbox::new("lookupfail");
    s.refuse("repos/me/x", "gh: Server Error (HTTP 502)");
    s.clone_at("x", "git@github.com:me/x.git", true);
    let out = s.estate(&["clones", "scan", s.root().to_str().unwrap()]);
    let rs = rows(&out);
    assert!(row_for(&rs, "LOOKUP-FAILED", "/x").2.contains("HTTP 502"));
    assert!(
        !has(&rs, "GONE", "/x"),
        "a server error must not read as deleted"
    );
    assert_eq!(out.status.code(), Some(2));
}

#[test]
fn a_crafted_remote_never_reaches_the_api() {
    let s = Sandbox::new("crafted");
    s.clone_at("evil", "git@github.com:../../user/emails.git", true);
    let out = s.estate(&["clones", "scan", s.root().to_str().unwrap()]);
    assert!(has(&rows(&out), "BAD-REMOTE", "/evil"));
    assert!(!s.gh_log().contains(".."), "gh was asked: {}", s.gh_log());
}

#[test]
fn offline_with_a_manifest_finds_missing_moved_and_misplaced() {
    let s = Sandbox::new("manifest");
    let manifest = s.dir.join("manifest.tsv");
    let archived = "me/old\ttrue\tfalse\tpublic\tmain\tx\n";
    fs::write(
        &manifest,
        format!(
            "# estate clones manifest v1\n{}{}{}{}{}",
            row("me/present"),
            row("me/absent"),
            row("metadatastician/moved"),
            row("me/placed"),
            archived
        ),
    )
    .unwrap();
    s.clone_at("present", "git@github.com:me/present.git", true);
    s.clone_at("stray", "git@github.com:hyperpolymath/moved.git", true);
    s.clone_at("somewhere/else", "git@github.com:me/placed.git", true);

    let root = s.root();
    let out = s.estate(&[
        "clones",
        "scan",
        "--offline",
        "--manifest",
        manifest.to_str().unwrap(),
        "--expect",
        root.to_str().unwrap(),
        root.to_str().unwrap(),
    ]);
    let rs = rows(&out);
    assert!(
        s.gh_log().is_empty(),
        "--offline asked GitHub: {}",
        s.gh_log()
    );

    let missing: Vec<&str> = rs
        .iter()
        .filter(|r| r.0 == "MISSING")
        .map(|r| r.2.as_str())
        .collect();
    assert_eq!(missing.len(), 2, "{missing:?}");
    assert!(missing.iter().any(|d| d.starts_with("me/absent ")));
    assert!(missing
        .iter()
        .any(|d| d.starts_with("metadatastician/moved ")));
    assert!(row_for(&rs, "PROBABLY-MOVED", "/stray")
        .2
        .contains("metadatastician/moved"));
    assert!(row_for(&rs, "MISPLACED", "/somewhere/else")
        .2
        .contains("belongs at"));
    assert!(!has(&rs, "MISPLACED", "/present"));
    let clone = rs
        .iter()
        .find(|r| r.0 == "MISSING" && r.2.starts_with("me/absent"))
        .unwrap();
    assert!(
        clone
            .3
            .starts_with("git clone git@github.com:me/absent.git"),
        "{clone:?}"
    );
}

#[test]
fn offline_needs_a_manifest() {
    let s = Sandbox::new("offline");
    let out = s.estate(&["clones", "scan", "--offline", s.root().to_str().unwrap()]);
    assert_eq!(out.status.code(), Some(2));
}

#[test]
fn a_shallow_clone_is_reported() {
    let s = Sandbox::new("shallow");
    let src = s.clone_at("src", "", false);
    fs::write(src.join("b"), "b").unwrap();
    git(&src, &["add", "b"]);
    git(&src, &["commit", "-q", "-m", "second"]);
    let url = format!("file://{}", src.display());
    git(&s.root(), &["clone", "-q", "--depth", "1", &url, "shallow"]);
    let out = s.estate(&["clones", "scan", s.root().join("shallow").to_str().unwrap()]);
    assert!(has(&rows(&out), "SHALLOW", "/shallow"));
}

#[test]
fn the_manifest_command_lists_owners_and_fails_closed() {
    let s = Sandbox::new("listing");
    s.answer("user", "me\n");
    s.answer("users/me", "User\n");
    s.answer("users/org1", "Organization\n");
    s.answer(
        "user/repos?affiliation=owner&per_page=100",
        &format!("{}{}", row("me/a"), row("me/b")),
    );
    s.answer("orgs/org1/repos?type=all&per_page=100", &row("org1/c"));
    let out_file = s.dir.join("m.tsv");

    let ok = s.estate(&[
        "clones",
        "manifest",
        "--owner",
        "me",
        "--owner",
        "org1",
        "--out",
        out_file.to_str().unwrap(),
    ]);
    assert_eq!(
        ok.status.code(),
        Some(0),
        "{}",
        String::from_utf8_lossy(&ok.stderr)
    );
    let text = fs::read_to_string(&out_file).unwrap();
    assert!(text.starts_with("# estate clones manifest v1\n"));
    for r in ["me/a", "me/b", "org1/c"] {
        assert!(text.contains(&format!("{r}\t")), "{text}");
    }
    assert!(s.gh_log().contains("--paginate"), "{}", s.gh_log());

    // A failed page leaves the previous manifest untouched.
    fs::write(&out_file, "PREVIOUS").unwrap();
    fs::remove_file(s.dir.join("stub/orgs_org1_repos_type_all_per_page_100.out")).unwrap();
    s.refuse(
        "orgs/org1/repos?type=all&per_page=100",
        "gh: Server Error (HTTP 500)",
    );
    let bad = s.estate(&[
        "clones",
        "manifest",
        "--owner",
        "me",
        "--owner",
        "org1",
        "--out",
        out_file.to_str().unwrap(),
    ]);
    assert_eq!(bad.status.code(), Some(2));
    assert_eq!(fs::read_to_string(&out_file).unwrap(), "PREVIOUS");

    // A listing that returns another owner's repository is refused.
    s.answer("users/org2", "Organization\n");
    s.answer("orgs/org2/repos?type=all&per_page=100", &row("intruder/x"));
    let odd = s.estate(&["clones", "manifest", "--owner", "org2"]);
    assert_eq!(odd.status.code(), Some(2));
}

#[test]
fn json_output_carries_the_same_findings() {
    let s = Sandbox::new("json");
    s.clone_at("lonely", "", false);
    let out = s.estate(&["clones", "scan", "--json", s.root().to_str().unwrap()]);
    let text = String::from_utf8_lossy(&out.stdout);
    assert!(
        text.starts_with('[') && text.trim_end().ends_with(']'),
        "{text}"
    );
    assert!(text.contains(r#""code":"NO-REMOTE""#), "{text}");
}

#[test]
fn the_scan_does_not_rewrite_a_repository_index() {
    let s = Sandbox::new("readonly");
    s.answer("repos/me/idx", &row("me/idx"));
    let repo = s.clone_at("idx", "git@github.com:me/idx.git", true);
    // A changed timestamp with unchanged content makes `git status` refresh
    // the index and write it back, unless optional locks are off.
    let later = std::time::SystemTime::now() + std::time::Duration::from_secs(3600);
    fs::File::options()
        .write(true)
        .open(repo.join("README"))
        .unwrap()
        .set_modified(later)
        .unwrap();
    let before = fs::read(repo.join(".git/index")).unwrap();
    s.estate(&["clones", "scan", s.root().to_str().unwrap()]);
    assert_eq!(
        fs::read(repo.join(".git/index")).unwrap(),
        before,
        "the scan rewrote .git/index"
    );

    // Control: plain git status does rewrite it in this state.
    git(&repo, &["status", "--porcelain"]);
    assert_ne!(
        fs::read(repo.join(".git/index")).unwrap(),
        before,
        "control failed: git status left the index alone"
    );
}
