// SPDX-License-Identifier: MPL-2.0
//! Command-line front end for `estate`.

use std::ffi::OsString;
use std::fs;
use std::path::PathBuf;
use std::process::ExitCode;

use estate::lookup::{Gh, Manifest, Resolver};
use estate::report::{self, Layout, Settings};
use estate::rulesets;
use estate::scan::{self, Git, Options};

const USAGE: &str = "\
estate: estate housekeeping without scripting

USAGE
  estate clones scan [OPTIONS] ROOT...
      Find every git clone under the ROOT directories and report what is wrong
      with each. Read-only: it never fetches, moves, deletes or edits anything.

      --manifest FILE    compare against a manifest from `estate clones manifest`
                         (also reports repositories with no clone: MISSING)
      --offline          do not ask GitHub; use only the manifest
      --expect DIR       where clones belong; reports MISPLACED otherwise
      --layout flat|owner  DIR/name (default) or DIR/owner/name
      --stale-days N     report clones untouched for N days (default 180)
      --max-depth N      how deep to look under each root (default 6)
      --skip NAME        also skip directories called NAME (repeatable)
      --include-archived, --include-forks
                         count archived repositories and forks as MISSING too
      --json             JSON instead of tab-separated text

  estate clones manifest --owner OWNER [--owner OWNER]... [--out FILE]
      Write the list of every repository the owners have on GitHub, using your
      own `gh` login. Copy the file to machines without a login and pass it to
      `scan --manifest ... --offline`.

  estate rulesets plan (--repo OWNER/NAME | --owner OWNER)... [OPTIONS]
      Compare each repository's rulesets with the aspect catalog
      (config/rulesets/aspects) and report what each missing aspect would
      have blocked in the last 90 days. Report-only unless --apply.

      --apply            add the missing aspects, DISABLED; never edits or deletes
      --aspect NAME      only this aspect (repeatable); opt-in aspects such as
                         Aspect-AllBranches-Lockdown are used only when named
      --catalog DIR      the catalog (default: config/rulesets/aspects)
      --no-evidence      skip the activity reads (faster)

EXIT STATUS
  0  nothing to act on    1  findings to act on    2  incomplete (read or write failed)

ENVIRONMENT
  ESTATE_GIT, ESTATE_GH   the git and gh programs to run (default: git, gh)
";

fn fail(msg: &str) -> ExitCode {
    eprintln!("estate: {msg}");
    ExitCode::from(2)
}

fn tool(var: &str, default: &str) -> OsString {
    std::env::var_os(var).unwrap_or_else(|| default.into())
}

fn value(args: &mut std::slice::Iter<String>, flag: &str) -> Result<String, String> {
    args.next()
        .cloned()
        .ok_or_else(|| format!("{flag} needs a value"))
}

fn scan_cmd(args: &[String]) -> Result<ExitCode, String> {
    let mut roots = Vec::new();
    let mut manifest_path = None;
    let mut offline = false;
    let mut expect = None;
    let mut layout = Layout::Flat;
    let mut stale_days = 180u64;
    let mut opts = Options::default();
    let mut json = false;
    let mut include_archived = false;
    let mut include_forks = false;

    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--manifest" => manifest_path = Some(PathBuf::from(value(&mut it, a)?)),
            "--offline" => offline = true,
            "--expect" => expect = Some(PathBuf::from(value(&mut it, a)?)),
            "--layout" => {
                layout = match value(&mut it, a)?.as_str() {
                    "flat" => Layout::Flat,
                    "owner" => Layout::Owner,
                    other => return Err(format!("--layout must be flat or owner, not {other:?}")),
                }
            }
            "--stale-days" => {
                stale_days = value(&mut it, a)?
                    .parse()
                    .map_err(|_| "--stale-days needs a number")?
            }
            "--max-depth" => {
                opts.max_depth = value(&mut it, a)?
                    .parse()
                    .map_err(|_| "--max-depth needs a number")?
            }
            "--skip" => {
                opts.skip.insert(value(&mut it, a)?);
            }
            "--include-archived" => include_archived = true,
            "--include-forks" => include_forks = true,
            "--json" => json = true,
            s if s.starts_with('-') => return Err(format!("unknown option {s}\n\n{USAGE}")),
            s => roots.push(PathBuf::from(s)),
        }
    }
    if roots.is_empty() {
        return Err(format!("name at least one directory to scan\n\n{USAGE}"));
    }
    if offline && manifest_path.is_none() {
        return Err(
            "--offline needs --manifest: without either, nothing can be checked against GitHub"
                .into(),
        );
    }

    let manifest = match &manifest_path {
        Some(p) => {
            let text =
                fs::read_to_string(p).map_err(|e| format!("cannot read {}: {e}", p.display()))?;
            Some(Manifest::parse(&text)?)
        }
        None => None,
    };
    let gh = (!offline).then(|| Gh {
        bin: tool("ESTATE_GH", "gh"),
    });
    let mut resolver = Resolver::new(manifest, gh);

    let git = Git {
        bin: tool("ESTATE_GIT", "git"),
    };
    let (found, walk_errors) = scan::discover(&roots, &opts);
    let repos: Vec<_> = found.into_iter().map(|f| scan::inspect(f, &git)).collect();

    let settings = Settings {
        expect: expect.map(|e| (e, layout)),
        stale_days,
        include_archived,
        include_forks,
    };
    let r = report::analyse(&repos, &walk_errors, &mut resolver, &settings);
    if json {
        print!("{}", report::render_json(&r));
    } else {
        print!("{}", report::render_tsv(&r));
    }
    eprintln!("{}", report::summary(&r, roots.len()));
    Ok(ExitCode::from(report::exit_code(&r) as u8))
}

fn manifest_cmd(args: &[String]) -> Result<ExitCode, String> {
    let mut owners = Vec::new();
    let mut out = None;
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--owner" => owners.push(value(&mut it, a)?),
            "--out" => out = Some(PathBuf::from(value(&mut it, a)?)),
            other => return Err(format!("unknown argument {other}\n\n{USAGE}")),
        }
    }
    if owners.is_empty() {
        return Err("name at least one --owner".into());
    }
    let gh = Gh {
        bin: tool("ESTATE_GH", "gh"),
    };
    let me = gh.login()?;
    let mut m = Manifest::default();
    for o in &owners {
        for e in gh.list_owner(o, &me)? {
            m.insert(e);
        }
    }
    let text = m.render();
    match out {
        // Write beside the target and rename, so a failed run never leaves a
        // truncated manifest that would report real repositories as missing.
        Some(p) => {
            let tmp = p.with_extension("partial");
            fs::write(&tmp, &text).map_err(|e| format!("cannot write {}: {e}", tmp.display()))?;
            fs::rename(&tmp, &p).map_err(|e| format!("cannot write {}: {e}", p.display()))?;
        }
        None => print!("{text}"),
    }
    eprintln!(
        "estate: {} repositories from {} owner(s)",
        m.entries.len(),
        owners.len()
    );
    Ok(ExitCode::SUCCESS)
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["clones", "scan", ..] => scan_cmd(&args[2..]),
        ["clones", "manifest", ..] => manifest_cmd(&args[2..]),
        ["rulesets", "plan", ..] => rulesets_cmd(&args[2..]),
        [] | ["help"] | ["--help"] | ["-h"] => {
            print!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        ["--version"] => {
            println!("estate {}", env!("CARGO_PKG_VERSION"));
            return ExitCode::SUCCESS;
        }
        _ => Err(format!("unknown command\n\n{USAGE}")),
    };
    result.unwrap_or_else(|e| fail(&e))
}

fn rulesets_cmd(args: &[String]) -> Result<ExitCode, String> {
    let mut repos = Vec::new();
    let mut owners = Vec::new();
    let mut only = Vec::new();
    let mut catalog = PathBuf::from("config/rulesets/aspects");
    let mut apply = false;
    let mut evidence = true;
    let mut it = args.iter();
    while let Some(a) = it.next() {
        match a.as_str() {
            "--repo" => repos.push(value(&mut it, a)?),
            "--owner" => owners.push(value(&mut it, a)?),
            "--aspect" => only.push(value(&mut it, a)?),
            "--catalog" => catalog = PathBuf::from(value(&mut it, a)?),
            "--apply" => apply = true,
            "--no-evidence" => evidence = false,
            other => return Err(format!("unknown argument {other}\n\n{USAGE}")),
        }
    }
    if repos.is_empty() && owners.is_empty() {
        return Err("name at least one --repo or --owner".into());
    }

    let mut aspects = rulesets::load_catalog(&catalog)?;
    if only.is_empty() {
        aspects.retain(|a| !a.optin);
    } else {
        for name in &only {
            if !aspects.iter().any(|a| a.name.eq_ignore_ascii_case(name)) {
                return Err(format!("no aspect named {name} in {}", catalog.display()));
            }
        }
        aspects.retain(|a| only.iter().any(|n| n.eq_ignore_ascii_case(&a.name)));
    }
    let hold = rulesets::read_list(&catalog.join("hold.txt"), false)?;
    let gcrypt_file = catalog
        .parent()
        .unwrap_or(&catalog)
        .join("gcrypt-vault-class.txt");
    let gcrypt = rulesets::read_list(&gcrypt_file, true)?;

    let gh = Gh {
        bin: tool("ESTATE_GH", "gh"),
    };
    let mut entries = Vec::new();
    for r in &repos {
        let (o, n) = rulesets::split_repo(r)?;
        match gh.repo(&o, &n) {
            estate::lookup::Upstream::Found(e) => entries.push(e),
            estate::lookup::Upstream::NotFound => return Err(format!("{r}: not found on GitHub")),
            other => return Err(format!("{r}: cannot read it: {other:?}")),
        }
    }
    if !owners.is_empty() {
        let me = gh.login()?;
        for o in &owners {
            entries.extend(gh.list_owner(o, &me)?);
        }
    }
    entries.sort_by(|a, b| {
        a.full_name
            .to_ascii_lowercase()
            .cmp(&b.full_name.to_ascii_lowercase())
    });
    entries.dedup_by(|a, b| a.full_name.eq_ignore_ascii_case(&b.full_name));

    let input = rulesets::PlanInput {
        gh: &gh,
        repos: entries,
        aspects,
        hold,
        gcrypt,
        apply,
        evidence,
    };
    let rows = rulesets::plan(&input);
    print!("{}", rulesets::render(&rows));
    eprintln!("{}", rulesets::summary(&rows, input.repos.len()));
    Ok(ExitCode::from(rulesets::exit_code(&rows) as u8))
}
