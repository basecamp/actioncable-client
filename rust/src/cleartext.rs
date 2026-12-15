use std::collections::HashSet;

use http::header::{AUTHORIZATION, COOKIE};
use http::{HeaderMap, HeaderName, Uri};
use url::Url;

/// The request headers that carry who the caller is. The client refuses to send any of them
/// over a cleartext connection to a host that isn't loopback or a development host. A
/// `HeaderMap` holds its names lowercased, so a `cookie` given by hand is this same name.
const CREDENTIAL_HEADERS: [HeaderName; 2] = [COOKIE, AUTHORIZATION];

/// Whether a dial to `url` carrying `headers` may go ahead: it carries no credential, or the
/// URL is `wss://` or `https://`, or it names a host [`permits_cleartext_host`] allows. A URL
/// that doesn't parse is refused when it would carry a credential, since nothing shows it is
/// safe and a custom transport may read it more loosely.
pub(crate) fn permits_dial(
    url: &str,
    headers: &HeaderMap,
    development_hosts: &HashSet<String>,
) -> bool {
    !carries_credentials(headers) || permits_credentials(url, development_hosts)
}

/// Whether `headers` sets a credential header to anything but empty.
fn carries_credentials(headers: &HeaderMap) -> bool {
    CREDENTIAL_HEADERS
        .iter()
        .any(|name| headers.get_all(name).iter().any(|value| !value.is_empty()))
}

/// Whether a credential may travel to `url`: it is `wss://` or `https://`, or `ws://` or
/// `http://` to a host [`permits_cleartext_host`] allows.
fn permits_credentials(url: &str, development_hosts: &HashSet<String>) -> bool {
    match Url::parse(url) {
        Ok(endpoint) => match endpoint.scheme() {
            "wss" | "https" => true,
            "ws" | "http" => written_host(url, &endpoint)
                .is_some_and(|host| permits_cleartext_host(&host, development_hosts)),
            _ => false,
        },
        Err(_) => false,
    }
}

/// The URL's host as it was written, ASCII-lowercased and with its brackets stripped, when
/// `url` and `http`, the parser the built-in transport dials with, both read it and agree
/// on it. `url` folds a host on its way in — IDNA maps U+212A KELVIN SIGN to `k` and a
/// fullwidth letter to its ASCII one, and it decodes percent escapes, drops tabs and reads
/// `0x7f.1` as `127.0.0.1` — so its host alone could match a name the URL never spelled.
/// `http::Uri` takes the authority as written, ASCII only, and the two agree only on a host
/// nothing was folded into.
fn written_host(url: &str, endpoint: &Url) -> Option<String> {
    let parsed = unbracket(endpoint.host_str()?);
    let uri = url.parse::<Uri>().ok()?;
    let written = unbracket(uri.host()?).to_ascii_lowercase();
    (written == parsed).then_some(written)
}

fn unbracket(host: &str) -> &str {
    host.strip_prefix('[')
        .and_then(|host| host.strip_suffix(']'))
        .unwrap_or(host)
}

/// Whether an ASCII-lowercased host may be reached over a cleartext scheme: it is loopback,
/// or a development host the caller listed.
fn permits_cleartext_host(host: &str, development_hosts: &HashSet<String>) -> bool {
    is_loopback_host(host) || (!host.is_empty() && development_hosts.contains(host))
}

/// Whether an ASCII-lowercased host is localhost, a name under .localhost (RFC 6761), or a
/// loopback literal. The comparison is exact: a trailing dot, a suffix, or a lookalike is
/// some other host.
fn is_loopback_host(host: &str) -> bool {
    host == "localhost" || host == "127.0.0.1" || host == "::1" || host.ends_with(".localhost")
}

/// How a URL appears in an error or a log line: its scheme, host, port and path. Userinfo,
/// the query and the fragment are dropped, since an Action Cable URL often carries a token
/// in its query. A URL that doesn't parse is named by that fact alone.
pub(crate) fn redact_url(url: &str) -> String {
    match Url::parse(url) {
        Ok(endpoint) => match endpoint.host_str() {
            Some(host) => match endpoint.port() {
                Some(port) => format!("{}://{host}:{port}{}", endpoint.scheme(), endpoint.path()),
                None => format!("{}://{host}{}", endpoint.scheme(), endpoint.path()),
            },
            None => UNPARSEABLE.to_string(),
        },
        Err(_) => UNPARSEABLE.to_string(),
    }
}

const UNPARSEABLE: &str = "(unparseable URL)";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redact_url_keeps_the_origin_and_path_only() {
        let cases = [
            (
                "wss://cable.example.com/cable",
                "wss://cable.example.com/cable",
            ),
            (
                "wss://user:pass@cable.example.com:8443/cable?token=t#fragment",
                "wss://cable.example.com:8443/cable",
            ),
            ("ws://[::1]:3000/cable?token=t", "ws://[::1]:3000/cable"),
            ("ws://cable.example.com:bad port/?token=t", UNPARSEABLE),
        ];

        for (url, redacted) in cases {
            assert_eq!(redacted, redact_url(url), "{url}");
        }
    }
}
