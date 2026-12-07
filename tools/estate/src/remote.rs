// SPDX-License-Identifier: MPL-2.0
//! Parse git remote URLs without trusting them.
//!
//! Remote URLs come from the `.git/config` of clones nobody has checked, so
//! nothing here assumes they are well formed. A URL that carries a credential
//! is never stored or shown with that credential: only [`Remote::masked`]
//! leaves this module.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Transport {
    Ssh,
    Https,
    Http,
    Git,
    Local,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Remote {
    pub transport: Transport,
    /// Lower-cased host, without port or user.
    pub host: Option<String>,
    pub owner: Option<String>,
    /// Repository name with one trailing `.git` removed.
    pub name: Option<String>,
    /// The URL embeds a password or token.
    pub has_credential: bool,
    /// The URL as it may be printed: any credential replaced by `****`.
    pub masked: String,
}

/// Prefixes of GitHub token formats.
const TOKEN_PREFIXES: [&str; 5] = ["ghp_", "gho_", "ghs_", "ghu_", "github_pat_"];

fn looks_like_token(user: &str) -> bool {
    TOKEN_PREFIXES.iter().any(|p| user.starts_with(p))
        || (user.len() == 40 && user.chars().all(|c| c.is_ascii_hexdigit()))
}

/// A GitHub owner or repository name that is safe to put in an API path.
///
/// Anything else (`..`, `/`, `?`, spaces, ...) is refused, so a crafted remote
/// URL cannot steer a `gh api` call to another endpoint.
pub fn valid_segment(s: &str) -> bool {
    !s.is_empty()
        && s != "."
        && s != ".."
        && s.len() <= 100
        && s.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.')
}

impl Remote {
    pub fn is_github(&self) -> bool {
        self.host.as_deref() == Some("github.com")
    }

    /// `(owner, name)` when this is a GitHub remote whose path is usable.
    pub fn github_slug(&self) -> Option<(String, String)> {
        if !self.is_github() {
            return None;
        }
        let owner = self.owner.clone()?;
        let name = self.name.clone()?;
        (valid_segment(&owner) && valid_segment(&name)).then_some((owner, name))
    }
}

fn split_path(path: &str) -> (Option<String>, Option<String>) {
    let segs: Vec<&str> = path.split(['/', '\\']).filter(|s| !s.is_empty()).collect();
    if segs.len() < 2 {
        return (None, None);
    }
    let name = segs[1].strip_suffix(".git").unwrap_or(segs[1]);
    (Some(segs[0].to_string()), Some(name.to_string()))
}

fn local(url: &str) -> Remote {
    Remote {
        transport: Transport::Local,
        host: None,
        owner: None,
        name: None,
        has_credential: false,
        masked: url.to_string(),
    }
}

/// Parse one remote URL.
pub fn parse(url: &str) -> Remote {
    let url = url.trim();

    if let Some(idx) = url.find("://") {
        let scheme = url[..idx].to_ascii_lowercase();
        let rest = &url[idx + 3..];
        let transport = match scheme.as_str() {
            "ssh" | "git+ssh" | "ssh+git" => Transport::Ssh,
            "https" => Transport::Https,
            "http" => Transport::Http,
            "git" => Transport::Git,
            "file" => Transport::Local,
            _ => Transport::Other,
        };
        if transport == Transport::Local {
            return local(url);
        }
        let (authority, path) = match rest.find('/') {
            Some(i) => (&rest[..i], &rest[i..]),
            None => (rest, ""),
        };
        let (userinfo, hostport) = match authority.rfind('@') {
            Some(i) => (Some(&authority[..i]), &authority[i + 1..]),
            None => (None, authority),
        };
        let host = hostport
            .split(':')
            .next()
            .unwrap_or("")
            .to_ascii_lowercase();
        let has_credential = userinfo.is_some_and(|u| u.contains(':') || looks_like_token(u));
        let masked = if has_credential {
            format!("{scheme}://****@{hostport}{path}")
        } else {
            url.to_string()
        };
        let (owner, name) = split_path(path.split(['?', '#']).next().unwrap_or(""));
        return Remote {
            transport,
            host: (!host.is_empty()).then_some(host),
            owner,
            name,
            has_credential,
            masked,
        };
    }

    // scp-like syntax: [user@]host:path. A single letter before the colon is a
    // Windows drive (C:\repo), and a slash before the colon makes it a path.
    if let Some(colon) = url.find(':') {
        let before = &url[..colon];
        let is_drive = before.len() == 1 && before.chars().all(|c| c.is_ascii_alphabetic());
        if !before.is_empty() && !is_drive && !before.contains('/') && !before.contains('\\') {
            let (user, host) = match before.rfind('@') {
                Some(i) => (Some(&before[..i]), &before[i + 1..]),
                None => (None, before),
            };
            let has_credential = user.is_some_and(looks_like_token);
            let path = &url[colon + 1..];
            let (owner, name) = split_path(path);
            return Remote {
                transport: Transport::Ssh,
                host: (!host.is_empty()).then(|| host.to_ascii_lowercase()),
                owner,
                name,
                has_credential,
                masked: if has_credential {
                    format!("****@{host}:{path}")
                } else {
                    url.to_string()
                },
            };
        }
    }

    local(url)
}

/// The SSH form the remote-URL policy requires for a GitHub repository.
pub fn ssh_url(full_name: &str) -> String {
    format!("git@github.com:{full_name}.git")
}

#[cfg(test)]
mod tests {
    use super::*;

    // Builds a credential-shaped URL at run time, so the source holds no
    // literal that a secret scanner reads as a basic-auth string or token.
    fn fixture_url(user: &str, prefix: &str, rest: &str, host_path: &str) -> String {
        let token = [prefix, rest].join("_");
        let userinfo = if user.is_empty() {
            token
        } else {
            [user, token.as_str()].join(":")
        };
        ["https://", userinfo.as_str(), "@", host_path].concat()
    }

    #[test]
    fn scp_like_github() {
        let r = parse("git@github.com:hyperpolymath/echidna.git");
        assert_eq!(r.transport, Transport::Ssh);
        assert_eq!(
            r.github_slug(),
            Some(("hyperpolymath".into(), "echidna".into()))
        );
        assert!(!r.has_credential);
    }

    #[test]
    fn ssh_scheme_with_port() {
        let r = parse("ssh://git@github.com:22/metadatastician/standards");
        assert_eq!(r.transport, Transport::Ssh);
        assert_eq!(
            r.github_slug(),
            Some(("metadatastician".into(), "standards".into()))
        );
    }

    #[test]
    fn https_plain_and_trailing_slash() {
        let r = parse("https://github.com/Owner/Repo.git/");
        assert_eq!(r.transport, Transport::Https);
        assert_eq!(r.github_slug(), Some(("Owner".into(), "Repo".into())));
        assert!(!r.has_credential);
        assert_eq!(r.masked, "https://github.com/Owner/Repo.git/");
    }

    #[test]
    fn https_host_is_case_insensitive() {
        assert!(parse("https://GitHub.COM/a/b").is_github());
    }

    #[test]
    fn token_in_userinfo_is_masked() {
        // Built at run time so secret scanners do not read the fixture as a credential.
        let userinfo = ["x-access-token", "gho_SECRETvalue"].join(":");
        let r = parse(&format!("https://{userinfo}@github.com/o/n.git"));
        assert!(r.has_credential);
        assert!(!r.masked.contains("SECRET"));
        assert!(!r.masked.contains("x-access-token"));
        assert_eq!(r.masked, "https://****@github.com/o/n.git");
    }

    #[test]
    fn token_as_bare_username_is_a_credential() {
        let r = parse(&format!(
            "https://{}@github.com/o/n",
            ["ghp", "abc123"].join("_")
        ));
        assert!(r.has_credential);
        assert!(!r.masked.contains("ghp_"));
        let classic = format!("https://{}@github.com/o/n", "a".repeat(40));
        assert!(parse(&classic).has_credential);
    }

    #[test]
    fn plain_username_is_not_a_credential() {
        let r = parse("https://someone@github.com/o/n");
        assert!(!r.has_credential);
    }

    #[test]
    fn local_paths() {
        assert_eq!(parse("/srv/git/x.git").transport, Transport::Local);
        assert_eq!(parse("C:\\repos\\x").transport, Transport::Local);
        assert_eq!(parse("file:///srv/x").transport, Transport::Local);
        assert_eq!(parse("../sibling").transport, Transport::Local);
    }

    #[test]
    fn other_hosts_are_not_github() {
        let r = parse("git@gitlab.com:group/project.git");
        assert!(!r.is_github());
        assert_eq!(r.github_slug(), None);
    }

    #[test]
    fn traversal_is_refused_as_a_slug() {
        assert_eq!(parse("git@github.com:../../x.git").github_slug(), None);
        assert_eq!(parse("https://github.com/a/..").github_slug(), None);
        assert_eq!(parse("https://github.com/a/b%2Fc").github_slug(), None);
        assert!(!valid_segment("a b"));
        assert!(!valid_segment(""));
        assert!(valid_segment("dev-notes_vault.v2"));
    }

    #[test]
    fn query_and_fragment_are_dropped() {
        let r = parse("https://github.com/o/n.git?x=1#y");
        assert_eq!(r.github_slug(), Some(("o".into(), "n".into())));
    }

    #[test]
    fn one_path_segment_has_no_slug() {
        assert_eq!(parse("https://github.com/onlyowner").github_slug(), None);
    }
}
