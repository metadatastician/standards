// SPDX-License-Identifier: MPL-2.0
// Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath)
//
// agda-postulates: list every postulate in an Agda import cone, with the
// BUILTIN binding that gives it its meaning (PROOF-POLICY section 8.4), as
// Agda itself reports them. It reads no Agda source.
//
//   agda-postulates --html-dir DIR [--cone FILE.dot]
//
// DIR is what `agda --html --html-dir=DIR ROOT.agda` wrote: one page per
// module of the cone, including the modules the prover supplies. In those
// pages Agda marks each name with the kind its own scope and type checking
// gave it, and links each occurrence to its definition site, so:
//   * a postulate is an anchor of class Postulate whose href is its own
//     position (its defining occurrence). Agda's lexer and parser decided
//     what was declared, so layout, explicit braces, semicolons, comments,
//     pragmas, string literals and whitespace are all Agda's business, not
//     this reader's;
//   * a binding is a {-# BUILTIN THING name #-} pragma whose name anchor
//     links to that definition site. It is matched by position, so two
//     postulates with one short name cannot share a binding.
//
// Output, one line per postulate, sorted: "module|name|binding", where
// binding is "BUILTIN THING", or "-" when no BUILTIN pragma binds it. The
// policy (which postulates are admissible) is the caller's:
// scripts/check-agda-trusted-base.sh.
//
// Exit 0: listed. Exit 2: usage. Exit 3: refused, because the pages do not
// have the shape this reader reads (a missing or extra page against --cone,
// an anchor it cannot place, a pragma it cannot read, two postulates with
// one name in one module, an entity it cannot decode). A refusal is a gate
// failure: extend the reader, never weaken it. Exit 1: an input could not
// be read at all.
//
// This is a port of scripts/agda-postulates.js (standards #1726) with the
// same output, exit codes and messages. Every scan below mirrors one of that
// file's regular expressions, in the same order, so the two agree on every
// page; the two places where they do not agree are listed in README.adoc.

pub mod core;

use std::cmp::Ordering;
use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::Path;

/// What a run produces: the exit code and the two streams.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Outcome {
    pub code: i32,
    pub stdout: String,
    pub stderr: String,
}

/// Why a run stopped early.
#[derive(Debug, PartialEq, Eq)]
pub enum Stop {
    /// Exit 2: the command line is wrong.
    Usage(String),
    /// Exit 3: the pages do not have the shape this reader reads.
    Refuse(String),
    /// Exit 1: an input could not be read.
    Io(String),
}

impl Stop {
    fn outcome(self) -> Outcome {
        let (code, msg) = match self {
            Stop::Usage(m) => (2, m),
            Stop::Refuse(m) => (3, format!("REFUSE {m}")),
            Stop::Io(m) => (1, m),
        };
        Outcome {
            code,
            stdout: String::new(),
            stderr: format!("agda-postulates: {msg}\n"),
        }
    }
}

const USAGE: &str = "usage: agda-postulates --html-dir DIR [--cone FILE.dot]";

/// JavaScript's `\s` (and the set `String.prototype.trim` removes):
/// WhiteSpace and LineTerminator of ECMA-262.
pub fn is_js_space(c: char) -> bool {
    matches!(
        c,
        '\u{9}' | '\u{a}' | '\u{b}' | '\u{c}' | '\u{d}' | ' ' | '\u{a0}' | '\u{1680}' | '\u{2000}'
            ..='\u{200a}'
                | '\u{2028}'
                | '\u{2029}'
                | '\u{202f}'
                | '\u{205f}'
                | '\u{3000}'
                | '\u{feff}'
    )
}

/// JavaScript's default string order: UTF-16 code units, not code points.
pub fn js_cmp(a: &str, b: &str) -> Ordering {
    a.encode_utf16().cmp(b.encode_utf16())
}

/// `JSON.stringify` of a string.
pub fn json_string(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 2);
    o.push('"');
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\u{8}' => o.push_str("\\b"),
            '\u{c}' => o.push_str("\\f"),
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

/// The five named entities this reader knows.
fn named_entity(name: &str) -> Option<char> {
    match name {
        "lt" => Some('<'),
        "gt" => Some('>'),
        "amp" => Some('&'),
        "quot" => Some('"'),
        "apos" => Some('\''),
        _ => None,
    }
}

/// Decode HTML entities: `&(#x[0-9a-fA-F]+|#[0-9]+|[A-Za-z]+);?`, globally.
/// A match without its `;` is refused, as is an unknown name. A `&` that
/// starts no match is kept as it is.
pub fn decode(s: &str) -> Result<String, Stop> {
    let b = s.as_bytes();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] != b'&' {
            // Copy up to the next '&' (an ASCII byte, so a char boundary).
            let next = s[i..].find('&').map_or(b.len(), |k| i + k);
            out.push_str(&s[i..next]);
            i = next;
            continue;
        }
        let start = i + 1;
        let run = |from: usize, ok: fn(u8) -> bool| {
            let mut e = from;
            while e < b.len() && ok(b[e]) {
                e += 1;
            }
            e
        };
        // The three alternatives, tried in the regex's order.
        let (kind, body_end) = if b.get(start) == Some(&b'#') && b.get(start + 1) == Some(&b'x') {
            let e = run(start + 2, |c| c.is_ascii_hexdigit());
            if e > start + 2 {
                (16, e)
            } else {
                (0, start)
            }
        } else {
            (0, start)
        };
        let (kind, body_end) = if kind == 0 && b.get(start) == Some(&b'#') {
            let e = run(start + 1, |c| c.is_ascii_digit());
            if e > start + 1 {
                (10, e)
            } else {
                (0, start)
            }
        } else {
            (kind, body_end)
        };
        let (kind, body_end) = if kind == 0 {
            let e = run(start, |c| c.is_ascii_alphabetic());
            if e > start {
                (1, e)
            } else {
                (0, start)
            }
        } else {
            (kind, body_end)
        };
        if kind == 0 {
            out.push('&');
            i = start;
            continue;
        }
        let terminated = b.get(body_end) == Some(&b';');
        let end = if terminated { body_end + 1 } else { body_end };
        let whole = &s[i..end];
        if !terminated {
            return Err(Stop::Refuse(format!(
                "an unterminated HTML entity {}",
                json_string(whole)
            )));
        }
        let decoded = match kind {
            16 | 10 => {
                let digits = if kind == 16 {
                    &s[start + 2..body_end]
                } else {
                    &s[start + 1..body_end]
                };
                // A surrogate or out-of-range code point has no character
                // (core::is_scalar). The JS reader crashed on the second and
                // emitted a lone surrogate for the first; this reader refuses
                // both.
                let cp = core::code_point(digits.as_bytes(), kind).filter(|&c| core::is_scalar(c));
                match cp.and_then(char::from_u32) {
                    Some(c) => c,
                    None => {
                        return Err(Stop::Refuse(format!(
                            "an HTML entity that is no character {whole}"
                        )))
                    }
                }
            }
            _ => match named_entity(&s[start..body_end]) {
                Some(c) => c,
                None => return Err(Stop::Refuse(format!("an unknown HTML entity {whole}"))),
            },
        };
        out.push(decoded);
        i = end;
    }
    Ok(out)
}

/// One token of a page: a non-empty anchor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tok {
    pub id: Option<String>,
    pub href: Option<String>,
    pub cls: Vec<String>,
    pub text: String,
}

fn show(v: &Option<String>) -> &str {
    v.as_deref().unwrap_or("undefined")
}

fn is_word(c: u8) -> bool {
    c.is_ascii_alphanumeric() || c == b'_'
}

/// Positions where `<a\b` matches.
fn anchor_opens(html: &str) -> Vec<usize> {
    let b = html.as_bytes();
    let mut v = Vec::new();
    let mut i = 0;
    while i + 1 < b.len() {
        if b[i] == b'<' && b[i + 1] == b'a' && (i + 2 == b.len() || !is_word(b[i + 2])) {
            v.push(i);
        }
        i += 1;
    }
    v
}

/// Parse the attributes of one anchor: `\s([a-z]+)="([^"]*)"`, globally,
/// then whatever is left must be white space.
fn attributes(page: &str, raw: &str) -> Result<HashMap<String, String>, Stop> {
    let mut attrs: HashMap<String, String> = HashMap::new();
    let mut rest = String::new();
    let chars: Vec<(usize, char)> = raw.char_indices().collect();
    let mut k = 0;
    while k < chars.len() {
        let (_, c) = chars[k];
        if is_js_space(c) {
            // [a-z]+
            let mut e = k + 1;
            while e < chars.len() && chars[e].1.is_ascii_lowercase() {
                e += 1;
            }
            if e > k + 1 && e + 1 < chars.len() && chars[e].1 == '=' && chars[e + 1].1 == '"' {
                // [^"]* then "
                let vstart = e + 2;
                let mut q = vstart;
                while q < chars.len() && chars[q].1 != '"' {
                    q += 1;
                }
                if q < chars.len() {
                    let key_from = chars[k + 1].0;
                    let key_to = chars[e].0;
                    let key = &raw[key_from..key_to];
                    let val_from = if vstart < chars.len() {
                        chars[vstart].0
                    } else {
                        raw.len()
                    };
                    let val = &raw[val_from..chars[q].0];
                    // The JS reader kept attributes in a plain object, where
                    // `"constructor" in {}` is already true; keep its refusal.
                    if attrs.contains_key(key) || key == "constructor" {
                        return Err(Stop::Refuse(format!(
                            "{page}: an anchor with two {key} attributes"
                        )));
                    }
                    attrs.insert(key.to_string(), decode(val)?);
                    k = q + 1;
                    continue;
                }
            }
        }
        rest.push(c);
        k += 1;
    }
    if !rest.trim_matches(is_js_space).is_empty() {
        return Err(Stop::Refuse(format!(
            "{page}: an anchor attribute this reader does not know: {raw}"
        )));
    }
    Ok(attrs)
}

/// The anchors of one page, in order. Agda writes each token of the source
/// as <a id="POS" [href="PAGE#POS"] class="KIND ...">TEXT</a>, and each
/// top-level name once more as an empty <a id="NAME"></a>. Mirrors
/// `/<a\b([^>]*)>([^<]*)<\/a>/g`.
pub fn anchors(page: &str, html: &str) -> Result<Vec<Tok>, Stop> {
    let b = html.as_bytes();
    let opens = anchor_opens(html);
    let mut out = Vec::new();
    let mut markers = 0usize;
    let mut from = 0usize;
    for &i in &opens {
        if i < from {
            continue;
        }
        // [^>]* then >
        let Some(gt) = html[i + 2..].find('>').map(|k| i + 2 + k) else {
            continue;
        };
        // [^<]* then </a>
        let Some(lt) = html[gt + 1..].find('<').map(|k| gt + 1 + k) else {
            continue;
        };
        if !b[lt..].starts_with(b"</a>") {
            continue;
        }
        let whole = &html[i..lt + 4];
        let raw_attrs = &html[i + 2..gt];
        let raw_text = &html[gt + 1..lt];
        from = lt + 4;
        let mut attrs = attributes(page, raw_attrs)?;
        if raw_text.is_empty() {
            // The empty <a id="NAME"></a> that marks a top-level name is not
            // a token. Any other empty anchor is a shape this reader does not
            // know.
            if attrs.contains_key("href")
                || attrs.contains_key("class")
                || !attrs.contains_key("id")
            {
                return Err(Stop::Refuse(format!(
                    "{page}: an empty anchor that is not a name marker: {whole}"
                )));
            }
            markers += 1;
            continue;
        }
        let cls = attrs
            .remove("class")
            .unwrap_or_default()
            .split(is_js_space)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .collect();
        out.push(Tok {
            id: attrs.remove("id"),
            href: attrs.remove("href"),
            cls,
            text: decode(raw_text)?,
        });
    }
    // Anything that looks like an anchor but was not read is a page this
    // reader does not understand.
    if opens.len() != out.len() + markers {
        return Err(Stop::Refuse(format!(
            "{page}: {} anchors this reader could not read",
            opens.len() as i64 - out.len() as i64 - markers as i64
        )));
    }
    Ok(out)
}

/// The module labels of an Agda dependency graph: `/label="([^"]*)"/g`.
pub fn cone_labels(dot: &str) -> BTreeSet<String> {
    let mut set = BTreeSet::new();
    let mut i = 0;
    while let Some(k) = dot[i..].find("label=\"") {
        let vstart = i + k + 7;
        match dot[vstart..].find('"') {
            Some(q) => {
                set.insert(dot[vstart..vstart + q].to_string());
                i = vstart + q + 1;
            }
            None => break,
        }
    }
    set
}

fn read(path: &Path) -> Result<String, Stop> {
    std::fs::read(path)
        .map(|b| String::from_utf8_lossy(&b).into_owned())
        .map_err(|e| Stop::Io(format!("cannot read {}: {e}", path.display())))
}

/// Parsed command line.
#[derive(Debug, PartialEq, Eq)]
pub struct Args {
    pub html_dir: String,
    pub cone: Option<String>,
}

pub fn parse_args(argv: &[String]) -> Result<Args, Stop> {
    let mut html_dir: Option<String> = None;
    let mut cone: Option<String> = None;
    let mut i = 0;
    while i < argv.len() {
        let a = &argv[i];
        if a == "--html-dir" {
            i += 1;
            html_dir = argv.get(i).cloned();
        } else if a == "--cone" {
            i += 1;
            cone = argv.get(i).cloned();
        } else {
            return Err(Stop::Usage(format!(
                "unknown argument {}\n{USAGE}",
                json_string(a)
            )));
        }
        i += 1;
    }
    let html_dir = html_dir
        .filter(|s| !s.is_empty())
        .ok_or_else(|| Stop::Usage(USAGE.to_string()))?;
    Ok(Args {
        html_dir,
        cone: cone.filter(|s| !s.is_empty()),
    })
}

/// The postulates of the pages in `args.html_dir`, as output lines.
pub fn list(args: &Args) -> Result<Vec<String>, Stop> {
    let dir = Path::new(&args.html_dir);
    if !std::fs::metadata(dir).map(|m| m.is_dir()).unwrap_or(false) {
        return Err(Stop::Usage(format!("not a directory: {}", args.html_dir)));
    }
    let entries = std::fs::read_dir(dir)
        .map_err(|e| Stop::Io(format!("cannot list {}: {e}", args.html_dir)))?;
    let mut pages: Vec<String> = Vec::new();
    for e in entries {
        let e = e.map_err(|e| Stop::Io(format!("cannot list {}: {e}", args.html_dir)))?;
        let name = e.file_name().to_string_lossy().into_owned();
        if name.ends_with(".html") {
            pages.push(name);
        }
    }
    pages.sort_by(|a, b| js_cmp(a, b));
    if pages.is_empty() {
        return Err(Stop::Refuse(format!(
            "no module pages in {}",
            args.html_dir
        )));
    }
    let modules: Vec<String> = pages
        .iter()
        .map(|p| p[..p.len() - ".html".len()].to_string())
        .collect();

    // Coverage: the pages must be exactly the cone Agda reported.
    if let Some(cone_path) = &args.cone {
        let cone = cone_labels(&read(Path::new(cone_path))?);
        if cone.is_empty() {
            return Err(Stop::Refuse(format!(
                "no modules in the dependency graph {cone_path}"
            )));
        }
        let have: HashSet<&str> = modules.iter().map(String::as_str).collect();
        let mut missing: Vec<&str> = cone
            .iter()
            .map(String::as_str)
            .filter(|m| !have.contains(m))
            .collect();
        missing.sort_by(|a, b| js_cmp(a, b));
        let extra: Vec<&str> = modules
            .iter()
            .map(String::as_str)
            .filter(|m| !cone.contains(*m))
            .collect();
        if !missing.is_empty() {
            return Err(Stop::Refuse(format!(
                "modules of the cone with no page: {}",
                missing.join(" ")
            )));
        }
        if !extra.is_empty() {
            return Err(Stop::Refuse(format!(
                "pages of modules outside the cone: {}",
                extra.join(" ")
            )));
        }
    }

    let mut defs: HashMap<String, (String, String)> = HashMap::new(); // "PAGE#POS" -> (module, name)
    let mut bindings: HashMap<String, String> = HashMap::new(); // "PAGE#POS" -> "BUILTIN THING"
    for (page, module) in pages.iter().zip(&modules) {
        let html = read(&dir.join(page))?;
        let toks = anchors(page, &html)?;
        if toks.is_empty() {
            return Err(Stop::Refuse(format!("{page}: no anchors")));
        }
        // Postulate definitions. The shell decides, per token and in order,
        // whether it is a definition (its href is its own position), and
        // stops at the first token it must refuse for another reason; the
        // core picks the definitions and the first repeated name among them.
        // Whichever refusal comes first in token order is the one reported,
        // as in the JS reader.
        let mut is_def: Vec<bool> = Vec::with_capacity(toks.len());
        let mut other: Option<(usize, String)> = None;
        for (k, t) in toks.iter().enumerate() {
            let mut def = false;
            if t.cls.iter().any(|c| c == "Postulate") {
                match (&t.href, &t.id) {
                    (Some(href), Some(id)) => {
                        if *href == format!("{page}#{id}") {
                            if t.text.is_empty() {
                                other =
                                    Some((k, format!("{page}: a postulate with no name at {id}")));
                                break;
                            }
                            def = true;
                        }
                    }
                    _ => {
                        other = Some((
                            k,
                            format!("{page}: a Postulate anchor with no position or link"),
                        ));
                        break;
                    }
                }
            }
            is_def.push(def);
        }
        let def_idx = core::selected(&is_def);
        let mut intern: HashMap<&str, u64> = HashMap::new();
        let names: Vec<u64> = def_idx
            .iter()
            .map(|&k| {
                let n = intern.len() as u64;
                *intern.entry(toks[k].text.as_str()).or_insert(n)
            })
            .collect();
        if let Some(r) = core::first_repeat(&names) {
            return Err(Stop::Refuse(format!(
                "{page}: two postulates named {} (this reader lists module|name, which would merge them)",
                toks[def_idx[r]].text
            )));
        }
        if let Some((_, msg)) = other {
            return Err(Stop::Refuse(msg));
        }
        for &k in &def_idx {
            let href = toks[k].href.clone().expect("a definition has an href");
            defs.insert(href, (module.clone(), toks[k].text.clone()));
        }
        // Pragmas: {-# BUILTIN THING name #-} binds the definition name links
        // to. The core pairs openers with closers; the shell reads each body.
        let is_sym = |t: &Tok, s: &str| t.text == s && t.cls.iter().any(|c| c == "Symbol");
        let open: Vec<bool> = toks.iter().map(|t| is_sym(t, "{-#")).collect();
        let close: Vec<bool> = toks.iter().map(|t| is_sym(t, "#-}")).collect();
        let (spans, unterminated) = core::pragma_spans(&open, &close);
        for (i, j) in spans {
            let body = &toks[i + 1..j];
            if body.is_empty() || body[0].text != "BUILTIN" {
                continue;
            }
            if body.len() != 3 || body[2].href.is_none() {
                let words: Vec<&str> = body.iter().map(|b| b.text.as_str()).collect();
                return Err(Stop::Refuse(format!(
                    "{page}: a BUILTIN pragma this reader cannot read at {}: {}",
                    show(&toks[j].id),
                    words.join(" ")
                )));
            }
            let href = body[2].href.as_ref().expect("checked above");
            if !href.contains('#') {
                return Err(Stop::Refuse(format!(
                    "{page}: a BUILTIN pragma whose name has no definition link"
                )));
            }
            let thing = format!("BUILTIN {}", body[1].text);
            if let Some(prev) = bindings.get(href) {
                if *prev != thing {
                    return Err(Stop::Refuse(format!(
                        "{page}: {} bound twice ({prev}, {thing})",
                        body[2].text
                    )));
                }
            }
            bindings.insert(href.clone(), thing);
        }
        if let Some(i) = unterminated {
            return Err(Stop::Refuse(format!(
                "{page}: an unterminated pragma at {}",
                show(&toks[i].id)
            )));
        }
    }

    let mut lines: Vec<String> = defs
        .iter()
        .map(|(pos, (m, n))| format!("{m}|{n}|{}", bindings.get(pos).map_or("-", String::as_str)))
        .collect();
    lines.sort_by(|a, b| js_cmp(a, b));
    Ok(lines)
}

/// The whole program, minus the process: arguments in, outcome out.
pub fn run(argv: &[String]) -> Outcome {
    let result = parse_args(argv).and_then(|a| list(&a));
    match result {
        Ok(lines) => {
            let mut stdout = lines.join("\n");
            if !lines.is_empty() {
                stdout.push('\n');
            }
            Outcome {
                code: 0,
                stdout,
                stderr: String::new(),
            }
        }
        Err(stop) => stop.outcome(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_the_five_entities_and_numbers() {
        assert_eq!(decode("&lt;&gt;&amp;&quot;&apos;").unwrap(), "<>&\"'");
        assert_eq!(decode("&#x2192;&#8594;").unwrap(), "\u{2192}\u{2192}");
        assert_eq!(decode("a & b").unwrap(), "a & b");
        assert_eq!(decode("&#x;").unwrap(), "&#x;");
    }

    #[test]
    fn refuses_bad_entities() {
        assert_eq!(
            decode("&amp").unwrap_err(),
            Stop::Refuse("an unterminated HTML entity \"&amp\"".into())
        );
        assert_eq!(
            decode("&nbsp;").unwrap_err(),
            Stop::Refuse("an unknown HTML entity &nbsp;".into())
        );
        assert!(matches!(decode("&#xD800;"), Err(Stop::Refuse(_))));
        assert!(matches!(decode("&#99999999999;"), Err(Stop::Refuse(_))));
        assert!(matches!(decode("&toString;"), Err(Stop::Refuse(_))));
    }

    #[test]
    fn orders_like_javascript() {
        // U+FF61 sorts after U+1D400 by code point, before it by UTF-16.
        assert_eq!(js_cmp("\u{1D400}", "\u{FF61}"), Ordering::Less);
        assert_eq!("\u{1D400}".cmp("\u{FF61}"), Ordering::Greater);
    }

    #[test]
    fn reads_tokens_and_markers() {
        let html =
            r#"<a id="X"></a><a id="5" href="M.html#5" class="Postulate">X</a> <abbr>no</abbr>"#;
        let t = anchors("M.html", html).unwrap();
        assert_eq!(t.len(), 1);
        assert_eq!(t[0].text, "X");
        assert_eq!(t[0].cls, vec!["Postulate"]);
    }

    #[test]
    fn refuses_what_it_cannot_read() {
        assert!(matches!(
            anchors("M.html", r#"<a id="1" data-x="1">y</a>"#),
            Err(Stop::Refuse(_))
        ));
        assert!(matches!(
            anchors("M.html", r#"<a id="1" class="K"></a>"#),
            Err(Stop::Refuse(_))
        ));
        assert!(matches!(
            anchors("M.html", r#"<a id="1">y<b></b></a>"#),
            Err(Stop::Refuse(_))
        ));
        assert!(matches!(
            anchors("M.html", r#"<a id="1" id="2">y</a>"#),
            Err(Stop::Refuse(_))
        ));
        assert!(matches!(
            anchors("M.html", r#"<a constructor="1">y</a>"#),
            Err(Stop::Refuse(_))
        ));
    }

    #[test]
    fn parses_arguments_like_the_js_reader() {
        assert_eq!(parse_args(&[]).unwrap_err(), Stop::Usage(USAGE.into()));
        assert!(
            matches!(parse_args(&["--x".into()]), Err(Stop::Usage(m)) if m.starts_with("unknown argument \"--x\""))
        );
        let a = parse_args(&["--html-dir".into(), "d".into(), "--cone".into()]).unwrap();
        assert_eq!(
            a,
            Args {
                html_dir: "d".into(),
                cone: None
            }
        );
    }

    #[test]
    fn cone_labels_are_read() {
        let s = cone_labels("digraph { m0[label=\"A.B\"]; m1[label=\"C\"]; }");
        assert_eq!(s.into_iter().collect::<Vec<_>>(), vec!["A.B", "C"]);
    }
}
