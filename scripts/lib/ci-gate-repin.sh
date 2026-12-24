# SPDX-License-Identifier: MPL-2.0
# shellcheck shell=bash
# SPDX-FileCopyrightText: 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# ci-gate-repin.sh — the --ci-gate / --fix-ci-gate mode of
# apply-workflow-pins-remote.sh. Sourced, never run.
#
# Re-points each profiled repository's .github/workflows/ci-gate.yml at one
# commit of hyperpolymath/proven-cicd-and-workflows. The rewrite itself is that
# suite's own `scripts/ci-gate-caller.sh render`, taken AT that commit; this file
# decides whether it is safe to run it, checks what it wrote, and opens the pull
# request as a draft. It never labels, marks ready, merges or approves.
# `gate-change-approved` is the owner's label alone.
#
# Walks the repositories that have a gate profile at the target commit, not the
# estate. One row per repository (REPO, ci-gate.yml, STATUS, DETAIL):
#   CI-GATE-FRESH          pinned at the target
#   CI-GATE-AHEAD          the pin already contains the target: left alone
#   CI-GATE-NONE           no ci-gate.yml on the default branch: not added
#   CI-GATE-ARCHIVED       archived: left alone
#   CI-GATE-SKIPPED        named by --skip
#   CI-GATE-WOULD-REPIN    dry run: what --fix-ci-gate would change
#   CI-GATE-PR-OPENED      --fix-ci-gate: the pull request's URL
#   CI-GATE-BRANCH-EXISTS  the re-pin branch and its open pull request are already
#                          there: nothing written
#   CI-GATE-REFUSED        it would be unsafe; DETAIL starts with the reason
#   CI-GATE-UNREADABLE     could not be read; never taken to mean "nothing to do"
#   CI-GATE-PR-FAILED      the branch, commit or pull request failed, or a re-pin
#                          branch is there with no open pull request
# Exit 1 when any row is REFUSED, UNREADABLE or PR-FAILED.
#
# REFUSALS
#   not-a-caller | mixed-pins | pin-not-40hex | pin-unknown
#   mixed-contexts         two check names in one caller
#   customised             the caller's YAML differs from the suite's template at
#                          its own pin (comments are ignored, and reported)
#   rules-unreadable       the required checks could not be read
#   context-required       a ruleset requires another spelling of the gate's name
#   guard-required         a ruleset requires the retired guard's check, which
#                          render would remove, so it would never report again
#   render                 upstream render refused: no profile at the target, an
#                          untested lock schema, or the repository's own
#                          scripts/check-lock-sync.sh rejecting the new lock
#   unexpected-change      something other than the gate's own files changed
#   verify                 the written caller is not what was asked for
#
# Upstream render runs the CONSUMER's scripts/check-lock-sync.sh, so render runs
# inside bubblewrap on a copy of the clone (cg_sandbox): no host HOME or /tmp,
# no other process, no network, an empty environment, and the host never runs
# git in the copy. Without bwrap the mode stops.

CG_SUITE_REPO=hyperpolymath/proven-cicd-and-workflows
# proven-cicd-and-workflows#264 (owner ruling 2026-12-16): each gate run is timed
# from its own start. Later suite commits rename the check, so they are not it.
CG_DEFAULT_SHA=682c7677df6e13f9fab2485def21629fc6305a4b
# Every caller template before the rename published this name.
CG_DEFAULT_CTX='CI/gate'
# The suite commit that folded the tamper guard into CI/gate (proven-cicd#190).
# The render at a target drops the old guard workflow, so a target without this
# commit would leave the repository with no working guard. No override.
CG_GUARD_SHA=6544e30d275c7a47b81ee3cc67528c869025a8f2
# No check holds a re-pin until the new gate is on the default branch, only the
# draft state, so every pull request text and the run summary carry this line.
CG_WARNING='Do not merge without the label, even if green.'
CG_CALLER=.github/workflows/ci-gate.yml
CG_LOCK=.github/workflows/actions.lock

# cg_row <repo> <status> <detail> <tsv>: one census row; refusals are also said
# on stderr, so a long run cannot bury them.
cg_row() {
  printf '%s\tci-gate.yml\t%s\t%s\n' "$1" "$2" "$3" >> "$4"
  case "$2" in
    CI-GATE-REFUSED|CI-GATE-UNREADABLE|CI-GATE-PR-FAILED)
      CG_BAD=$((CG_BAD+1)); log "  ${2#CI-GATE-} $1: $3" ;;
  esac
}

# cg_profiles <suite> <sha>: owner/name of every gate profile, less the suite.
cg_profiles() {
  git -C "$1" ls-tree -r --name-only "$2" -- profiles/ci-gate/ 2>/dev/null \
    | sed -n 's|^profiles/ci-gate/\([^/]*/[^/]*\)\.json$|\1|p' \
    | { grep -vixF "$CG_SUITE_REPO" || true; }
}

# cg_suite_jobs <caller>: one line per job that calls the suite's gate reusable:
# <job id> TAB <pin> TAB <context or empty> TAB <checks permission or empty>.
cg_suite_jobs() {
  yq -o=json '.' "$1" 2>/dev/null | jq -r --arg want "${CG_SUITE_REPO}/.github/workflows/ci-gate.yml@" '
    (.jobs // {}) | to_entries[]
    | select((.value.uses // "") | ascii_downcase | startswith($want | ascii_downcase))
    | [ .key, (.value.uses | split("@")[1]), (.value.with.context // ""),
        ((.value.permissions | if type == "object" then .checks else null end) // "") ]
    | @tsv'
}

# cg_yaml <file>: the file as sorted JSON, so comments and layout do not count.
cg_yaml() { yq -o=json '.' "$1" 2>/dev/null | jq -S -c .; }

# cg_template_at <suite> <pin> <context> <out>: the suite's caller template as it
# was at <pin>, with the pin and context filled in.
cg_template_at() {
  local raw
  raw=$(git -C "$1" show "$2:templates/ci-gate-caller.yml" 2>/dev/null) || return 1
  raw=${raw//__CICD_SUITE_SHA__/$2}
  raw=${raw//"context: \"${CG_DEFAULT_CTX}\""/"context: \"$3\""}
  printf '%s\n' "$raw" > "$4"
}

# cg_comment_diff <a> <b>: 0 when the two files' comment lines differ.
cg_comment_diff() {
  [ "$(grep -E '^[[:space:]]*#' "$1" || true)" != "$(grep -E '^[[:space:]]*#' "$2" || true)" ]
}

# cg_guard_names <checkout>: every name a retired guard job can report under, its
# id and its `name:`, one per line. A matrix job reports as `<name> (values)`, so
# the caller also matches that prefix. Returns 1 when a name cannot be known.
cg_guard_names() {
  local f names
  for f in "$1"/.github/workflows/ci-gate-tamper-guard*.yml "$1"/.github/workflows/ci-gate-tamper-guard*.yaml; do
    [ -f "$f" ] || continue
    names=$(yq -o=json '.' "$f" 2>/dev/null | jq -r '(.jobs // {}) | to_entries[] | .key, (.value.name // empty)') || return 1
    # An expression in a name is only resolved at run time.
    # shellcheck disable=SC2016  # a literal ${{ is what is looked for
    [[ $names != *'${{'* ]] || return 1
    printf '%s\n' "$names"
  done
}

# cg_required <repo> <branch>: required status-check names, from rulesets and
# from classic protection. Returns 1 when either could not be read.
cg_required() {
  local rules classic err
  err=$(mktemp)
  if ! rules=$(gh api --paginate "repos/$1/rules/branches/$2" \
        --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' 2>"$err"); then
    rm -f "$err"; return 1
  fi
  if ! classic=$(gh api "repos/$1/branches/$2/protection/required_status_checks" \
        --jq '(.contexts // [])[], ((.checks // [])[] | .context)' 2>"$err"); then
    # An unprotected branch answers 404. Anything else is "could not look".
    grep -q 'HTTP 404' "$err" || { rm -f "$err"; return 1; }
    classic=""
  fi
  rm -f "$err"
  printf '%s\n%s\n' "$rules" "$classic" | sed '/^$/d' | sort -u
}

# cg_clone <dest> <repo>: a depth-1 clone with the caller's gh login. The offline
# tests replace gh.
cg_clone() {
  gh repo clone "$2" "$1" -- -q --depth 1 >/dev/null 2>&1
}

# cg_sandbox <checkout copy> <suite copy> <toolsdir> <command...>: run the command
# where it can see /usr, the suite's public scripts and the copy, and nothing
# else: no host HOME or /tmp, no other process, no network, an empty environment.
# The host never runs git in the copy afterwards, so nothing planted in its .git
# can run here.
cg_sandbox() {
  local box=$1 suite=$2 tools=$3 d t p
  shift 3
  local args=(--unshare-all --die-with-parent --new-session --clearenv --ro-bind /usr /usr)
  for d in /bin /sbin /lib /lib64 /lib32; do
    if [ -L "$d" ]; then args+=(--symlink "$(readlink "$d")" "$d")
    elif [ -d "$d" ]; then args+=(--ro-bind "$d" "$d"); fi
  done
  for d in /etc/alternatives /etc/ld.so.cache /etc/ld.so.conf /etc/ld.so.conf.d; do args+=(--ro-bind-try "$d" "$d"); done
  args+=(--proc /proc --dev /dev --tmpfs /tmp --dir /sandbox/home --dir /sandbox/bin
         --setenv HOME /sandbox/home --setenv LANG C.UTF-8 --setenv PATH /sandbox/bin:/usr/bin:/bin)
  # Tools installed outside /usr are bound one file at a time.
  for t in yq jq git; do
    p=$(command -v "$t") && p=$(readlink -f "$p") || return 1
    case "$p" in /usr/*) args+=(--symlink "$p" "/sandbox/bin/$t") ;; *) args+=(--ro-bind "$p" "/sandbox/bin/$t") ;; esac
  done
  args+=(--ro-bind "$suite" /sandbox/suite --ro-bind "$tools" /sandbox/tools
         --bind "$box" /sandbox/checkout --chdir /sandbox/checkout)
  # bwrap stays inside as process 1, so ITS environment must be empty as well.
  local bwrap; bwrap=$(command -v bwrap) || return 1
  env -i "$bwrap" "${args[@]}" -- "$@"
}

# cg_changes <original> <copy>: "<M|A|D> <path>" per difference outside .git, by
# reading the files; 1 when anything but the gate's own regular files differs.
cg_changes() {
  local a=$1 b=$2 path code rc=0
  while IFS= read -r -d '' path; do
    path=${path#./}
    if [ -L "$a/$path" ] || [ -L "$b/$path" ]; then
      [ -L "$a/$path" ] && [ -L "$b/$path" ] && [ "$(readlink "$a/$path")" = "$(readlink "$b/$path")" ] && continue
      code=T
    elif [ ! -e "$a/$path" ]; then code=A
    elif [ ! -e "$b/$path" ]; then code=D
    elif [ -f "$a/$path" ] && [ -f "$b/$path" ]; then
      cmp -s "$a/$path" "$b/$path" && continue
      code=M
    else code=T
    fi
    printf '%s %s\n' "$code" "${path//[[:cntrl:]]/?}"
    case "$code $path" in
      "M $CG_CALLER"|"A $CG_CALLER"|"M $CG_LOCK") ;;
      "D .github/workflows/ci-gate-tamper-guard"*.yml|"D .github/workflows/ci-gate-tamper-guard"*.yaml)
        [[ $path != *$'\n'* ]] || rc=1 ;;
      *) rc=1 ;;
    esac
  done < <({ (cd "$a" && find . -path ./.git -prune -o \( -type f -o -type l \) -print0)
             (cd "$b" && find . -path ./.git -prune -o \( -type f -o -type l -o -type p -o -type s \) -print0); } | sort -zu)
  return "$rc"
}

# cg_linked <checkout>: 0 when a path the gate is read from or written to is a
# symbolic link, which could point anywhere.
cg_linked() {
  local p
  for p in .github .github/workflows "$CG_CALLER" "$CG_LOCK" scripts scripts/check-lock-sync.sh \
           "$1"/.github/workflows/ci-gate-tamper-guard*; do
    p=${p#"$1"/}
    [ ! -L "$1/$p" ] || return 0
  done
  return 1
}

# cg_payload <repo> <branch> <head> <headline> <body> <checkout> <changes>: the
# createCommitOnBranch request, with additions and deletions.
cg_payload() {
  local code path
  while read -r code path; do
    [ -n "$code" ] || continue
    if [ "$code" = D ]; then
      jq -n --arg path "$path" '{deletion: {path: $path}}'
    else
      jq -n --arg path "$path" --arg contents "$(base64 -w0 < "$6/$path")" \
        '{addition: {path: $path, contents: $contents}}'
    fi
  done <<< "$7" | jq -s --arg repo "$1" --arg branch "$2" --arg oid "$3" \
    --arg headline "$4" --arg body "$5" '{
      query: "mutation($input: CreateCommitOnBranchInput!) { createCommitOnBranch(input: $input) { commit { oid } } }",
      variables: { input: {
        branch: { repositoryNameWithOwner: $repo, branchName: $branch },
        expectedHeadOid: $oid,
        message: { headline: $headline, body: $body },
        fileChanges: {
          additions: [ .[] | .addition // empty ],
          deletions: [ .[] | .deletion // empty ] } } } }'
}

# cg_open_pr <repo>: the URL of the open pull request from the re-pin branch, or
# nothing. Returns 1 when that could not be asked.
cg_open_pr() {
  gh pr list --repo "$1" --head "$CG_BRANCH" --state open --json url --jq '.[0].url // empty' 2>/dev/null
}

# cg_land <repo> <base> <head> <checkout> <changes> <headline> <body>: branch,
# verified commit and pull request. Prints the URL.
cg_land() {
  local repo=$1 base=$2 head=$3 dir=$4 changes=$5 headline=$6 body=$7 resp oid pr
  gh api "repos/${repo}/git/refs" -X POST -f "ref=refs/heads/${CG_BRANCH}" -f "sha=${head}" >/dev/null 2>&1 || return 1
  resp=$(cg_payload "$repo" "$CG_BRANCH" "$head" "$headline" "$body" "$dir" "$changes" \
           | gh api graphql --input - 2>&1)
  oid=$(printf '%s' "$resp" | jq -r '.data.createCommitOnBranch.commit.oid // empty' 2>/dev/null)
  if ! [[ "$oid" =~ ^[0-9a-f]{40}$ ]]; then
    log "  land: createCommitOnBranch failed for ${repo}: $(printf '%s' "$resp" | head -c 300)"
    gh api -X DELETE "repos/${repo}/git/refs/heads/${CG_BRANCH}" >/dev/null 2>&1
    return 1
  fi
  # A draft cannot be merged, whatever colour the gate shows. If GitHub refuses
  # one, open nothing: there is no fall-back to a pull request ready to merge.
  if ! pr=$(gh pr create --draft --repo "$repo" --head "$CG_BRANCH" --base "$base" --title "$headline" --body "$body" 2>"$dir.pr-error"); then
    # The answer can be lost after the pull request was made. Delete the branch
    # only when it is certain there is none; an orphan would look finished.
    pr=$(cg_open_pr "$repo") || return 1
    if [ -z "$pr" ]; then
      log "  land: no draft pull request for ${repo}: $(tr -d '\000-\037' < "$dir.pr-error" | head -c 300)"
      gh api -X DELETE "repos/${repo}/git/refs/heads/${CG_BRANCH}" >/dev/null 2>&1
      return 1
    fi
  fi
  printf '%s\n' "$pr"
}

# cg_repo <repo> <suite> <sha> <toolsdir> <workdir> <tsv>: judge one repository,
# and in --fix-ci-gate mode land it.
cg_repo() {
  local repo=$1 suite=$2 sha=$3 tools=$4 work=$5 tsv=$6
  local meta archived branch dir jobs pins ctx head
  if ! meta=$(gh api "repos/${repo}" --jq '"\(.archived) \(.default_branch)"' 2>/dev/null); then
    cg_row "$repo" CI-GATE-UNREADABLE "repository metadata" "$tsv"; return
  fi
  read -r archived branch <<< "$meta"
  [ "$archived" = false ] || { cg_row "$repo" CI-GATE-ARCHIVED - "$tsv"; return; }

  dir="$work/${repo/\//_}"
  cg_clone "$dir" "$repo" || { cg_row "$repo" CI-GATE-UNREADABLE "clone failed" "$tsv"; return; }
  head=$(git -C "$dir" rev-parse HEAD 2>/dev/null) || { cg_row "$repo" CI-GATE-UNREADABLE "no HEAD" "$tsv"; return; }
  git -C "$dir" remote remove origin >/dev/null 2>&1
  ! cg_linked "$dir" || { cg_row "$repo" CI-GATE-REFUSED "unexpected-change: a gate file or its folder is a symbolic link" "$tsv"; return; }
  [ -f "$dir/$CG_CALLER" ] || { cg_row "$repo" CI-GATE-NONE - "$tsv"; return; }

  jobs=$(cg_suite_jobs "$dir/$CG_CALLER") || { cg_row "$repo" CI-GATE-UNREADABLE "$CG_CALLER does not parse" "$tsv"; return; }
  [ -n "$jobs" ] || { cg_row "$repo" CI-GATE-REFUSED "not-a-caller: no job uses the suite's ci-gate.yml" "$tsv"; return; }
  pins=$(cut -f2 <<< "$jobs" | sort -u)
  [ "$(wc -l <<< "$pins")" -eq 1 ] || { cg_row "$repo" CI-GATE-REFUSED "mixed-pins: $(tr '\n' ' ' <<< "$pins")" "$tsv"; return; }
  [[ $pins =~ ^[0-9a-f]{40}$ ]] || { cg_row "$repo" CI-GATE-REFUSED "pin-not-40hex: $pins" "$tsv"; return; }

  if [ "$pins" = "$sha" ]; then cg_row "$repo" CI-GATE-FRESH - "$tsv"; return; fi
  # A pin can be a pull-request head that no branch holds; fetch it by name.
  git -C "$suite" cat-file -e "${pins}^{commit}" 2>/dev/null \
    || git -C "$suite" fetch -q origin "$pins" >/dev/null 2>&1
  git -C "$suite" cat-file -e "${pins}^{commit}" 2>/dev/null \
    || { cg_row "$repo" CI-GATE-REFUSED "pin-unknown: ${pins:0:12} is not in the suite clone" "$tsv"; return; }
  if git -C "$suite" merge-base --is-ancestor "$sha" "$pins"; then
    cg_row "$repo" CI-GATE-AHEAD "${pins:0:12} already contains ${sha:0:12}" "$tsv"; return
  fi

  # `// ""` above keeps an omitted context as an empty field: it is the old name.
  ctx=$(cut -f3 <<< "$jobs" | sed "s|^\$|${CG_DEFAULT_CTX}|" | sort -u)
  [ "$(wc -l <<< "$ctx")" -eq 1 ] || { cg_row "$repo" CI-GATE-REFUSED "mixed-contexts: $(tr '\n' '|' <<< "$ctx")" "$tsv"; return; }

  local expected="$work/expected.yml" note=""
  cg_template_at "$suite" "$pins" "$ctx" "$expected" \
    || { cg_row "$repo" CI-GATE-REFUSED "customised: no template at ${pins:0:12} to compare with" "$tsv"; return; }
  [ "$(cg_yaml "$dir/$CG_CALLER")" = "$(cg_yaml "$expected")" ] \
    || { cg_row "$repo" CI-GATE-REFUSED "customised: $CG_CALLER differs from the template at its own pin ${pins:0:12}; rendering would overwrite that" "$tsv"; return; }
  cg_comment_diff "$dir/$CG_CALLER" "$expected" && note="local comments in ci-gate.yml will be replaced"

  local required guard_names g r
  required=$(cg_required "$repo" "$branch") || { cg_row "$repo" CI-GATE-REFUSED "rules-unreadable: required checks on $branch" "$tsv"; return; }
  guard_names=$(cg_guard_names "$dir") || { cg_row "$repo" CI-GATE-REFUSED "guard-required: a guard job name cannot be read" "$tsv"; return; }
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    if [[ ${r,,} =~ ^ci\ ?/\ ?gate$ && $r != "$ctx" ]]; then
      cg_row "$repo" CI-GATE-REFUSED "context-required: the rules require '$r' and the caller publishes '$ctx'" "$tsv"; return
    fi
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      if [[ $r == "$g" || $r == "$g / "* || $r == "$g ("* || ${r,,} == *tamper* ]]; then
        cg_row "$repo" CI-GATE-REFUSED "guard-required: the rules require '$r', which the removed guard workflow reports" "$tsv"; return
      fi
    done <<< "$guard_names"
  done <<< "$required"

  # The files to commit come from a render in which no code of this repository
  # runs. Its lock checker then runs in a second render, on a second copy, and
  # only the result is kept: nothing it writes can reach the pull request.
  local out rc=0 box="$work/box" checked="$work/checked"
  local render=(bash /sandbox/tools/scripts/ci-gate-caller.sh render --suite /sandbox/suite
                --suite-sha "$sha" --repo "$repo" --checkout /sandbox/checkout --context "$ctx")
  rm -rf "$box" "$checked"
  if ! cp -a "$dir" "$box" || ! cp -a "$dir" "$checked"; then cg_row "$repo" CI-GATE-UNREADABLE "copy failed" "$tsv"; return; fi
  out=$(cg_sandbox "$box" "$work/suite.git" "$tools" "${render[@]}" --skip-consumer-checker 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then
    out=$(cg_sandbox "$checked" "$work/suite.git" "$tools" "${render[@]}" 2>&1) || rc=$?
  fi
  out=${out//[$'\001'-$'\010'$'\013'-$'\037']/}
  if [ "$rc" -ne 0 ]; then
    local why
    why=$(grep -m1 -E '^(REFUSED|ci-gate-caller\.sh:)' <<< "$out" || tail -n 1 <<< "$out")
    case "$why" in
      "REFUSED consumer-lock-checker"*) why="the repository's scripts/check-lock-sync.sh rejects the new lock; update that checker first" ;;
    esac
    cg_row "$repo" CI-GATE-REFUSED "render: ${why//$'\t'/ }" "$tsv"; return
  fi

  local changes edited
  # A checker has no business writing; say so if it did. Safety does not rest on this.
  edited=$(cg_changes "$box" "$checked" || true)
  [ -z "$edited" ] || { cg_row "$repo" CI-GATE-REFUSED "unexpected-change: the lock checker changed files: $(tr '\n' ';' <<< "$edited")" "$tsv"; return; }
  changes=$(cg_changes "$dir" "$box") || { cg_row "$repo" CI-GATE-REFUSED "unexpected-change: $(tr '\n' ';' <<< "$changes")" "$tsv"; return; }
  [ -n "$changes" ] || { cg_row "$repo" CI-GATE-REFUSED "verify: render changed nothing though the pin is old" "$tsv"; return; }
  local after
  after=$(cg_suite_jobs "$box/$CG_CALLER") || after=""
  if [ -z "$after" ] \
     || awk -F'\t' -v s="$sha" -v c="$ctx" '$2 != s || $3 != c || $4 != "read" { bad = 1 } END { exit bad ? 0 : 1 }' <<< "$after"; then
    cg_row "$repo" CI-GATE-REFUSED "verify: every gate job must pin ${sha:0:12}, publish '$ctx' and hold 'checks: read'" "$tsv"; return
  fi

  local summary
  summary="${pins:0:12} -> ${sha:0:12}, check '$ctx', $(tr '\n' ';' <<< "$changes")${note:+ $note}"
  if [ "$CG_FIX" -ne 1 ]; then
    cg_row "$repo" CI-GATE-WOULD-REPIN "$summary" "$tsv"; return
  fi

  local ref open
  ref=$(gh api "repos/${repo}/git/ref/heads/${CG_BRANCH}" --jq .object.sha 2>/dev/null || true)
  if [[ $ref =~ ^[0-9a-f]{40}$ ]]; then
    if ! open=$(cg_open_pr "$repo"); then
      cg_row "$repo" CI-GATE-PR-FAILED "$CG_BRANCH exists and its pull requests could not be read" "$tsv"
    elif [ -n "$open" ]; then
      cg_row "$repo" CI-GATE-BRANCH-EXISTS "$CG_BRANCH $open" "$tsv"
    else
      cg_row "$repo" CI-GATE-PR-FAILED "$CG_BRANCH exists with no open pull request: check it, delete it and run again" "$tsv"
    fi
    return
  fi
  CG_TRIED=$((CG_TRIED+1))
  local headline body url
  headline="chore(ci): re-pin CI gate to ${sha:0:12}"
  body=$(printf '%s\n\n%s\n\nRe-points %s from %s to %s of %s.\nThe check keeps its name, %s.\n\nFiles:\n%s\n\nThis changes the gate'"'"'s own files, so the owner applies the label\ngate-change-approved, after the newest commit. Until this merges, the default\nbranch runs the old gate, which can write success on this pull request without\nthe label. It opens as a draft: mark it ready only after reading it and adding\nthe label. The applier does not apply labels, mark ready, merge or approve.%s' \
    "Opened by the standards pin applier (scripts/apply-workflow-pins-remote.sh --fix-ci-gate)." \
    "$CG_WARNING" \
    "$CG_CALLER" "$pins" "$sha" "$CG_SUITE_REPO" "$ctx" "- ${changes//$'\n'/$'\n'- }" \
    "${note:+$'\n\nNote: '"$note"'.'}")
  if url=$(cg_land "$repo" "$branch" "$head" "$box" "$changes" "$headline" "$body"); then
    log "  OPENED ${repo}: ${url}"; cg_row "$repo" CI-GATE-PR-OPENED "$url" "$tsv"
  else
    cg_row "$repo" CI-GATE-PR-FAILED "$summary" "$tsv"
  fi
}

# cg_main <1 to open pull requests, else 0>: reads CG_SUITE, CG_SHA, CG_SKIP and the
# applier's ONLY_REPO, LIMIT and OUT_FILE.
cg_main() {
  CG_FIX=$1
  local suite=$CG_SUITE sha=${CG_SHA:-$CG_DEFAULT_SHA}
  command -v jq >/dev/null || { log "FATAL: jq is needed."; exit 2; }
  [[ "$(yq --version 2>/dev/null)" == *mikefarah* ]] || { log "FATAL: mikefarah yq v4 is needed."; exit 2; }
  if [ -z "$suite" ] || ! git -C "$suite" rev-parse --git-dir >/dev/null 2>&1; then
    log "FATAL: --suite <dir> must be a local clone of ${CG_SUITE_REPO}."; exit 2
  fi
  suite=$(cd "$suite" && pwd)
  [ "$(git -C "$suite" rev-parse --is-shallow-repository)" = false ] \
    || { log "FATAL: the suite clone is shallow, so ancestry cannot be judged; run git fetch --unshallow."; exit 2; }
  [[ $sha =~ ^[0-9a-f]{40}$ ]] || { log "FATAL: --suite-sha must be a 40-hex commit."; exit 2; }
  git -C "$suite" cat-file -e "${sha}^{commit}" 2>/dev/null || { log "FATAL: ${sha} is not in ${suite}."; exit 2; }
  if git -C "$suite" rev-parse -q --verify refs/remotes/origin/main >/dev/null \
     && ! git -C "$suite" merge-base --is-ancestor "$sha" refs/remotes/origin/main; then
    log "FATAL: ${sha} is not on the suite's origin/main."; exit 2
  fi
  if ! git -C "$suite" merge-base --is-ancestor "$CG_GUARD_SHA" "$sha" 2>/dev/null; then
    log "FATAL: ${sha} is from before the tamper guard moved inside CI/gate (${CG_GUARD_SHA:0:12}); pin that commit or later."; exit 2
  fi
  CG_BRANCH="chore/repin-ci-gate-${sha:0:12}"
  CG_BAD=0; CG_TRIED=0
  [ "$CG_FIX" -eq 1 ] || log "== MODE: --ci-gate dry run (writes nothing) =="
  [ "$CG_FIX" -eq 1 ] && log "== MODE: --fix-ci-gate (will open pull requests; never labels or merges) =="

  local work tsv tools repos repo
  work=$(mktemp -d); tsv="$work/census.tsv"; tools="$work/tools"
  WORKDIR=$work; trap 'rm -rf "${WORKDIR:-}"' EXIT
  mkdir -p "$tools"
  # The rewrite scripts AS THEY WERE at the target, whatever the clone has out.
  if ! git -C "$suite" archive "$sha" scripts 2>/dev/null | tar -x -C "$tools" \
     || [ ! -f "$tools/scripts/ci-gate-caller.sh" ]; then
    log "FATAL: ${sha} has no scripts/ci-gate-caller.sh."; exit 2
  fi

  # A bare copy: the sandbox never sees the caller's clone or its config.
  git clone -q --bare "$suite" "$work/suite.git" || { log "FATAL: cannot copy the suite."; exit 2; }
  mkdir -p "$work/probe"
  if ! command -v bwrap >/dev/null || ! cg_sandbox "$work/probe" "$work/suite.git" "$tools" true >/dev/null 2>&1; then
    log "FATAL: bubblewrap (bwrap) with user namespaces is needed. Each repository's own lock checker runs inside it, and never outside."; exit 2
  fi

  repos=$(cg_profiles "$suite" "$sha")
  [ -n "$repos" ] || { log "FATAL: no gate profiles at ${sha}; refusing to report a clean run that walked nothing."; exit 1; }
  if [ "$CG_OWNERS_GIVEN" -eq 1 ]; then
    repos=$(awk -F/ -v want=",${OWNERS,,}," 'index(want, "," tolower($1) ",")' <<< "$repos")
    [ -n "$repos" ] || { log "FATAL: no profiled repository belongs to --owners ${OWNERS}."; exit 1; }
  fi
  if [ -n "$ONLY_REPO" ]; then
    repos=$(grep -ixF "$ONLY_REPO" <<< "$repos") \
      || { log "FATAL: --only ${ONLY_REPO} has no gate profile at ${sha}."; exit 1; }
  fi

  printf 'REPO\tWORKFLOW\tSTATUS\tDETAIL\n' > "$tsv"
  local walked=0
  for repo in $repos; do
    [ "$LIMIT" -gt 0 ] && [ "$CG_FIX" -eq 1 ] && [ "$CG_TRIED" -ge "$LIMIT" ] && break
    [ "$LIMIT" -gt 0 ] && [ "$CG_FIX" -ne 1 ] && [ "$walked" -ge "$LIMIT" ] && break
    walked=$((walked+1))
    case ",${CG_SKIP,,}," in
      *",${repo,,},"*) cg_row "$repo" CI-GATE-SKIPPED - "$tsv"; continue ;;
    esac
    cg_repo "$repo" "$suite" "$sha" "$tools" "$work" "$tsv"
  done

  log "== walked ${walked} profiled repo(s); ${CG_BAD} refused, unreadable or failed =="
  log "== A re-pin needs the label gate-change-approved from the owner. ${CG_WARNING}"
  log "== Each re-pin opens as a draft, so it cannot be merged until it is marked ready."
  awk -F'\t' 'NR>1{c[$3]++} END{for(k in c) printf "   %-28s %d\n", k, c[k]}' "$tsv" >&2
  if [ -n "$OUT_FILE" ]; then cp "$tsv" "$OUT_FILE"; log "== census: ${OUT_FILE} =="; else cat "$tsv"; fi
  [ "$CG_BAD" -eq 0 ]
}
