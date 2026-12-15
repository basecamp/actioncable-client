import { CleartextCredentialsError } from "./errors.js";

/**
 * The request headers that carry who the caller is. The client refuses to send
 * any of them over a cleartext connection to a host that isn't loopback or a
 * development host.
 */
const CREDENTIAL_HEADERS = ["Cookie", "Authorization"];

/**
 * Refuses a dial that would put a credential header on the wire in cleartext:
 * a `ws://` or `http://` URL whose host is neither loopback nor one
 * `developmentHosts` lists. A URL that doesn't parse is refused too when it
 * would carry a credential, since nothing shows it is safe and a custom
 * transport may read it more loosely than `URL` does. `wss://`, `https://`,
 * and a request carrying no credential pass.
 */
export function checkCleartextCredentials(
  rawURL: string,
  headers: Headers,
  developmentHosts: ReadonlySet<string>,
): CleartextCredentialsError | null {
  if (!carriesCredentials(headers) || permitsCredentials(rawURL, developmentHosts)) {
    return null;
  } else {
    return new CleartextCredentialsError();
  }
}

/**
 * Whether a credential may travel to `rawURL`: it is `wss://` or `https://`,
 * or names a host `permitsCleartextHost` allows.
 */
function permitsCredentials(rawURL: string, developmentHosts: ReadonlySet<string>): boolean {
  let endpoint: URL;
  try {
    endpoint = new URL(rawURL);
  } catch {
    return false;
  }

  switch (asciiLower(endpoint.protocol)) {
    case "wss:":
    case "https:":
      return true;
    case "ws:":
    case "http:":
      return plainAuthority(rawURL) && permitsCleartextHost(endpoint.hostname, developmentHosts);
    default:
      return false;
  }
}

/**
 * Whether `rawURL` writes out, after `//`, the host `URL` reads from it. `URL`
 * decodes percent-escapes and maps a Unicode host through IDNA, which folds
 * U+212A KELVIN SIGN to `k`, and it ends the authority at a backslash where
 * another parser reads on to the last `@`. In each case the host it reports can
 * be one the URL as written never named, and a transport parsing the string its
 * own way could dial another. So the authority is printable ASCII running to
 * `/`, `?`, `#` or the end, with no backslash, and its host has no
 * percent-escape. A URL without the `//`, which `URL` reads as though it had
 * one, is refused for the same reason.
 */
function plainAuthority(rawURL: string): boolean {
  const authority = /^[^:/?#]+:\/\/([^/?#]*)/.exec(rawURL)?.[1];
  if (authority === undefined || !/^[\x21-\x5b\x5d-\x7e]*$/.test(authority)) {
    return false;
  } else {
    return !authority.slice(authority.lastIndexOf("@") + 1).includes("%");
  }
}

/**
 * Whether `headers` sets a credential header to anything but empty. `Headers`
 * already compares names without regard to case.
 */
function carriesCredentials(headers: Headers): boolean {
  return CREDENTIAL_HEADERS.some((name) => {
    const value = headers.get(name);
    return value !== null && value !== "";
  });
}

/**
 * Whether `host`, a URL's hostname, may be reached over a cleartext scheme: it
 * is loopback, or a development host the caller listed. The brackets `URL`
 * keeps around an IPv6 literal are stripped first.
 */
function permitsCleartextHost(host: string, developmentHosts: ReadonlySet<string>): boolean {
  const bare = asciiLower(host.replace(/^\[(.*)\]$/, "$1"));

  return isLoopbackHost(bare) || (bare !== "" && developmentHosts.has(bare));
}

/**
 * Whether an ASCII-lowercased host is localhost, a name under .localhost (RFC
 * 6761), or a loopback literal. The comparison is exact: a trailing dot, a
 * suffix, or a lookalike is some other host.
 */
function isLoopbackHost(host: string): boolean {
  return (
    host === "localhost" || host === "127.0.0.1" || host === "::1" || host.endsWith(".localhost")
  );
}

/**
 * Lowercases `s` in ASCII alone. `toLowerCase` is Unicode-aware, which would
 * let a lookalike host match a listed one.
 */
export function asciiLower(s: string): string {
  return s.replace(/[A-Z]/g, (c) => String.fromCharCode(c.charCodeAt(0) + 32));
}

/**
 * How a URL appears in an error or a log line: its scheme, host, and path.
 * Userinfo, the query, and the fragment are dropped, since an Action Cable URL
 * often carries a token in its query. A URL that doesn't parse is named by
 * that fact alone.
 */
export function redactURL(rawURL: string): string {
  let endpoint: URL;
  try {
    endpoint = new URL(rawURL);
  } catch {
    return "(unparseable URL)";
  }

  if (endpoint.host === "") {
    return "(unparseable URL)";
  } else {
    return `${endpoint.protocol}//${endpoint.host}${endpoint.pathname}`;
  }
}
