// SPDX-License-Identifier: MPL-2.0
//! End-to-end tests for `estate rulesets plan`, against a stand-in `gh` that
//! answers from files, records every call, and keeps each POST body it receives.

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::atomic::{AtomicUsize, Ordering};

static COUNTER: AtomicUsize = AtomicUsize::new(0);

struct Stub {
    dir: PathBuf,
}

fn key(api_path: &str) -> String {
    api_path
        .chars()
        .map(|c| if "/?&=".contains(c) { '_' } else { c })
        .collect()
}

impl Stub {
    fn new(tag: &str) -> Stub {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!("estate-rs-{}-{tag}-{n}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("stub")).unwrap();
        let gh = dir.join("gh");
        fs::write(
            &gh,
            r#"#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LOG"
shift
[ "$1" = "--paginate" ] && shift
key=$(printf '%s' "$1" | sed 's#[/?&=]#_#g')
case " $* " in
  *" -X POST "*)
    cat > "$STUB_DIR/posted-$key.json"
    if [ -f "$STUB_DIR/$key.post.out" ]; then cat "$STUB_DIR/$key.post.out"; exit 0; fi
    echo "gh: Validation Failed (HTTP 422)" >&2; exit 1 ;;
esac
if [ -f "$STUB_DIR/$key.out" ]; then cat "$STUB_DIR/$key.out"; exit 0; fi
if [ -f "$STUB_DIR/$key.err" ]; then cat "$STUB_DIR/$key.err" >&2; exit 1; fi
echo "gh: Not Found (HTTP 404)" >&2
exit 1
"#,
        )
        .unwrap();
        fs::set_permissions(&gh, fs::Permissions::from_mode(0o755)).unwrap();
        fs::write(dir.join("gh.log"), "").unwrap();
        Stub { dir }
    }

    fn answer(&self, api_path: &str, body: &str) {
        fs::write(
            self.dir.join("stub").join(format!("{}.out", key(api_path))),
            body,
        )
        .unwrap();
    }

    fn answer_post(&self, api_path: &str, body: &str) {
        fs::write(
            self.dir
                .join("stub")
                .join(format!("{}.post.out", key(api_path))),
            body,
        )
        .unwrap();
    }

    fn refuse(&self, api_path: &str, message: &str) {
        fs::write(
            self.dir.join("stub").join(format!("{}.err", key(api_path))),
            message,
        )
        .unwrap();
    }

    fn posted(&self, api_path: &str) -> Option<String> {
        fs::read_to_string(
            self.dir
                .join("stub")
                .join(format!("posted-{}.json", key(api_path))),
        )
        .ok()
    }

    fn log(&self) -> String {
        fs::read_to_string(self.dir.join("gh.log")).unwrap()
    }

    /// A repository with the given live rulesets (`id<TAB>source` lines and one row each).
    fn repo(&self, full: &str, rulesets: &[(&str, &str)]) {
        self.answer(
            &format!("repos/{full}"),
            &format!("{full}\tfalse\tfalse\tpublic\tmain\tT\n"),
        );
        let list: String = rulesets
            .iter()
            .map(|(id, _)| format!("{id}\tRepository\n"))
            .collect();
        self.answer(
            &format!("repos/{full}/rulesets?includes_parents=true&per_page=100"),
            &list,
        );
        for (id, row) in rulesets {
            self.answer(
                &format!("repos/{full}/rulesets/{id}?includes_parents=true"),
                &format!("{row}\n"),
            );
        }
    }

    fn quiet_activity(&self, full: &str) {
        for kind in ["force_push", "push", "branch_deletion"] {
            self.answer(
                &format!(
                    "repos/{full}/activity?activity_type={kind}&time_period=quarter&per_page=100"
                ),
                "",
            );
        }
        self.answer(&format!("repos/{full}/branches?per_page=100"), "");
    }

    fn run(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_estate"))
            .args(["rulesets", "plan", "--catalog", catalog().to_str().unwrap()])
            .args(args)
            .env("ESTATE_GH", self.dir.join("gh"))
            .env("STUB_LOG", self.dir.join("gh.log"))
            .env("STUB_DIR", self.dir.join("stub"))
            .output()
            .unwrap()
    }
}

impl Drop for Stub {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

fn catalog() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../config/rulesets/aspects")
}

/// (status, repo, aspect, detail)
fn rows(o: &Output) -> Vec<(String, String, String, String)> {
    String::from_utf8_lossy(&o.stdout)
        .lines()
        .skip(1)
        .map(|l| {
            let f: Vec<&str> = l.splitn(4, '\t').collect();
            (
                f[0].into(),
                f[1].into(),
                f[2].into(),
                f.get(3).copied().unwrap_or("").into(),
            )
        })
        .collect()
}

fn find<'a>(
    rs: &'a [(String, String, String, String)],
    status: &str,
    aspect: &str,
) -> Vec<&'a str> {
    rs.iter()
        .filter(|r| r.0 == status && r.2 == aspect)
        .map(|r| r.3.as_str())
        .collect()
}

const NOFP: &str = "Aspect-AllBranches-NoForcePush";
const SIGNED: &str = "Aspect-AllBranches-Signed";
const SEP: char = '\u{1f}';

#[test]
fn report_only_measures_what_each_missing_aspect_would_block() {
    let s = Stub::new("report");
    let floor =
        "Branch-Floor\tbranch\tactive\t0\t~DEFAULT_BRANCH\t\tdeletion,non_fast_forward".to_string();
    s.repo("me/x", &[("11", &floor)]);
    s.quiet_activity("me/x");
    s.answer(
        "repos/me/x/activity?activity_type=force_push&time_period=quarter&per_page=100",
        "refs/heads/feature\nrefs/heads/dependabot/npm/y\nrefs/heads/feature\n",
    );
    s.answer(
        "repos/me/x/branches?per_page=100",
        "main\taaaa\nfeat\tbbbb\n",
    );
    s.answer("repos/me/x/commits/aaaa", "true\n");
    s.answer("repos/me/x/commits/bbbb", "false\n");

    let o = s.run(&["--repo", "me/x"]);
    let rs = rows(&o);
    assert_eq!(find(&rs, "WOULD-ADD", NOFP).len(), 1, "{rs:#?}");
    assert_eq!(find(&rs, "WOULD-ADD", SIGNED).len(), 1);
    // Dependabot's own force-pushes are outside the aspect, so two, not three.
    assert_eq!(
        find(&rs, "WOULD-BLOCK", NOFP)[0],
        "would have blocked 2 force-push(es) in the last 90 days (feature 2)",
        "{rs:#?}"
    );
    assert!(
        find(&rs, "WOULD-BLOCK", SIGNED)[0].starts_with("1 of 2 branch heads are unsigned"),
        "{rs:#?}"
    );
    // Opt-in aspects are not planned unless named.
    assert!(!rs.iter().any(|r| r.2.contains("Lockdown")));
    assert!(!s.log().contains("POST"), "report-only wrote: {}", s.log());
    assert_eq!(o.status.code(), Some(1));
}

#[test]
fn apply_adds_the_catalog_body_disabled_and_reads_it_back() {
    let s = Stub::new("apply");
    s.repo("me/x", &[]);
    s.answer_post("repos/me/x/rulesets", "900\n");
    s.answer(
        "repos/me/x/rulesets/900",
        &format!("{NOFP}\tbranch\tdisabled\t0\t~ALL\trefs/heads/dependabot/**\tnon_fast_forward\n"),
    );

    let o = s.run(&[
        "--repo",
        "me/x",
        "--aspect",
        NOFP,
        "--apply",
        "--no-evidence",
    ]);
    let rs = rows(&o);
    assert_eq!(
        find(&rs, "ADDED", NOFP),
        vec!["ruleset 900, disabled"],
        "{rs:#?}"
    );
    let body = s.posted("repos/me/x/rulesets").expect("nothing was posted");
    let shipped = fs::read_to_string(catalog().join(format!("{NOFP}.json"))).unwrap();
    assert_eq!(
        body.trim_end(),
        shipped.trim_end(),
        "the body sent is not the catalog file"
    );
    assert!(body.contains(r#""enforcement":"disabled""#));
    assert!(!s.log().contains(" PUT") && !s.log().contains("PATCH") && !s.log().contains("DELETE"));
    assert_eq!(o.status.code(), Some(0));
}

#[test]
fn a_read_back_that_differs_is_a_failure() {
    let s = Stub::new("readback");
    s.repo("me/x", &[]);
    s.answer_post("repos/me/x/rulesets", "900\n");
    s.answer(
        "repos/me/x/rulesets/900",
        &format!("{NOFP}\tbranch\tactive\t0\t~ALL\t\tnon_fast_forward\n"),
    );
    let o = s.run(&[
        "--repo",
        "me/x",
        "--aspect",
        NOFP,
        "--apply",
        "--no-evidence",
    ]);
    assert!(find(&rows(&o), "FAIL", NOFP)[0].contains("check it by hand"));
    assert_eq!(o.status.code(), Some(2));
}

#[test]
fn an_active_zero_bypass_ruleset_on_all_branches_covers_an_aspect() {
    let s = Stub::new("covered");
    let rich = "Rich\tbranch\tactive\t0\t~ALL\t\tnon_fast_forward,required_signatures,deletion"
        .to_string();
    s.repo("me/x", &[("5", &rich)]);
    let o = s.run(&["--repo", "me/x", "--apply"]);
    let rs = rows(&o);
    assert_eq!(find(&rs, "COVERED", NOFP), vec!["already enforced by Rich"]);
    assert_eq!(
        find(&rs, "COVERED", SIGNED),
        vec!["already enforced by Rich"]
    );
    assert!(
        !s.log().contains("POST") && !s.log().contains("activity"),
        "{}",
        s.log()
    );
    assert_eq!(o.status.code(), Some(0));
}

#[test]
fn a_bypassable_or_narrower_ruleset_is_not_a_cover() {
    let s = Stub::new("notcover");
    let bypass =
        "Rich\tbranch\tactive\t2\t~ALL\t\tnon_fast_forward,required_signatures".to_string();
    let unknown =
        "Odd\tbranch\tactive\t?\t~ALL\t\tnon_fast_forward,required_signatures".to_string();
    let narrow = format!("Some\tbranch\tactive\t0\t~ALL{SEP}x\trefs/heads/release/**\tnon_fast_forward,required_signatures");
    s.repo("me/x", &[("5", &bypass), ("6", &unknown), ("7", &narrow)]);
    let o = s.run(&["--repo", "me/x", "--no-evidence"]);
    let rs = rows(&o);
    assert_eq!(find(&rs, "WOULD-ADD", NOFP).len(), 1, "{rs:#?}");
    assert_eq!(find(&rs, "WOULD-ADD", SIGNED).len(), 1, "{rs:#?}");
}

#[test]
fn held_vault_archived_fork_and_007_repositories_are_never_read_or_written() {
    let s = Stub::new("skips");
    for (full, archived, fork) in [
        ("hyperpolymath/echidna", false, false),
        ("hyperpolymath/memory-vault", false, false),
        ("me/old", true, false),
        ("me/upstream", false, true),
        ("hyperpolymath/007", false, false),
    ] {
        s.answer(
            &format!("repos/{full}"),
            &format!("{full}\t{archived}\t{fork}\tpublic\tmain\tT\n"),
        );
    }
    let o = s.run(&[
        "--repo",
        "hyperpolymath/echidna",
        "--repo",
        "hyperpolymath/memory-vault",
        "--repo",
        "me/old",
        "--repo",
        "me/upstream",
        "--repo",
        "hyperpolymath/007",
        "--apply",
    ]);
    let rs = rows(&o);
    let status = |r: &str| {
        rs.iter()
            .find(|x| x.1 == r)
            .map(|x| x.0.as_str())
            .unwrap_or("none")
    };
    assert_eq!(status("hyperpolymath/echidna"), "HOLD");
    assert_eq!(status("hyperpolymath/memory-vault"), "SKIP");
    assert_eq!(status("me/old"), "SKIP");
    assert_eq!(status("me/upstream"), "SKIP");
    assert_eq!(status("hyperpolymath/007"), "SKIP");
    assert!(
        !s.log().contains("rulesets"),
        "a skipped repository was read: {}",
        s.log()
    );
    assert_eq!(o.status.code(), Some(0));
}

#[test]
fn a_failed_read_writes_nothing() {
    let s = Stub::new("readfail");
    s.answer("repos/me/x", "me/x\tfalse\tfalse\tpublic\tmain\tT\n");
    s.refuse(
        "repos/me/x/rulesets?includes_parents=true&per_page=100",
        "gh: Server Error (HTTP 502)",
    );
    let o = s.run(&["--repo", "me/x", "--apply"]);
    assert!(rows(&o)
        .iter()
        .any(|r| r.0 == "ERROR" && r.3.contains("nothing written")));
    assert!(!s.log().contains("POST"));
    assert_eq!(o.status.code(), Some(2));
}

#[test]
fn a_catalog_body_that_is_not_disabled_stops_the_run() {
    let s = Stub::new("badcatalog");
    let dir = s.dir.join("rulesets/aspects");
    fs::create_dir_all(&dir).unwrap();
    fs::write(s.dir.join("rulesets/gcrypt-vault-class.txt"), "x/y\n").unwrap();
    let body = fs::read_to_string(catalog().join(format!("{NOFP}.json")))
        .unwrap()
        .replace("disabled", "active");
    fs::write(dir.join("a.json"), body).unwrap();
    let o = Command::new(env!("CARGO_BIN_EXE_estate"))
        .args([
            "rulesets",
            "plan",
            "--catalog",
            dir.to_str().unwrap(),
            "--repo",
            "me/x",
            "--apply",
        ])
        .env("ESTATE_GH", s.dir.join("gh"))
        .env("STUB_LOG", s.dir.join("gh.log"))
        .env("STUB_DIR", s.dir.join("stub"))
        .output()
        .unwrap();
    assert_eq!(o.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&o.stderr).contains("disabled"));
    assert!(
        s.log().is_empty(),
        "GitHub was asked before the catalog was vetted"
    );
}

#[test]
fn a_missing_vault_list_stops_the_run() {
    let s = Stub::new("novault");
    let dir = s.dir.join("rulesets/aspects");
    fs::create_dir_all(&dir).unwrap();
    fs::copy(catalog().join(format!("{NOFP}.json")), dir.join("a.json")).unwrap();
    let o = Command::new(env!("CARGO_BIN_EXE_estate"))
        .args([
            "rulesets",
            "plan",
            "--catalog",
            dir.to_str().unwrap(),
            "--repo",
            "me/x",
        ])
        .env("ESTATE_GH", s.dir.join("gh"))
        .env("STUB_LOG", s.dir.join("gh.log"))
        .env("STUB_DIR", s.dir.join("stub"))
        .output()
        .unwrap();
    assert_eq!(o.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&o.stderr).contains("gcrypt-vault-class.txt"));
}

#[test]
fn an_opt_in_aspect_runs_only_when_named() {
    let s = Stub::new("optin");
    s.repo("me/x", &[]);
    s.quiet_activity("me/x");
    let o = s.run(&["--repo", "me/x", "--aspect", "Aspect-AllBranches-Lockdown"]);
    let rs = rows(&o);
    assert_eq!(
        find(&rs, "WOULD-ADD", "Aspect-AllBranches-Lockdown").len(),
        1,
        "{rs:#?}"
    );
    assert!(!rs.iter().any(|r| r.2 == NOFP));
    assert!(find(&rs, "WOULD-BLOCK", "Aspect-AllBranches-Lockdown")
        .iter()
        .any(|d| d.contains("push(es)")));
}
