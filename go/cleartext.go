package actioncable

import (
	"net/http"
	"net/url"
	"strings"
)

// credentialHeaders are the request headers that carry who the caller is. The
// client refuses to send any of them over a cleartext connection to a host that
// isn't loopback or a development host.
var credentialHeaders = []string{"Cookie", "Authorization"}

// checkCleartextCredentials refuses a dial that would put a credential header on
// the wire in cleartext: a ws:// or http:// URL whose host is neither loopback
// nor one WithDevelopmentHosts lists. A URL that doesn't parse is refused too
// when it would carry a credential, since nothing shows it is safe and a custom
// transport may read it more loosely than net/url. wss://, https://, and a
// request carrying no credential pass.
func checkCleartextCredentials(rawURL string, header http.Header, developmentHosts map[string]bool) error {
	if !carriesCredentials(header) || permitsCredentials(rawURL, developmentHosts) {
		return nil
	} else {
		return ErrCleartextCredentials
	}
}

// permitsCredentials reports whether a credential may travel to rawURL: it is
// wss:// or https://, or names a host permitsCleartextHost allows.
func permitsCredentials(rawURL string, developmentHosts map[string]bool) bool {
	endpoint, err := url.Parse(rawURL)
	if err != nil {
		return false
	}

	switch asciiLower(endpoint.Scheme) {
	case "wss", "https":
		return true
	case "ws", "http":
		return permitsCleartextHost(endpoint.Hostname(), developmentHosts)
	default:
		return false
	}
}

// carriesCredentials reports whether header sets a credential header to anything
// but empty. Names are compared without regard to case, since a header map built
// by hand needn't be canonical.
func carriesCredentials(header http.Header) bool {
	for name, values := range header {
		for _, credential := range credentialHeaders {
			if strings.EqualFold(name, credential) && hasValue(values) {
				return true
			}
		}
	}

	return false
}

func hasValue(values []string) bool {
	for _, value := range values {
		if value != "" {
			return true
		}
	}

	return false
}

// permitsCleartextHost reports whether host, a URL's Hostname with port and
// brackets stripped, may be reached over a cleartext scheme: it is loopback, or
// a development host the caller listed.
func permitsCleartextHost(host string, developmentHosts map[string]bool) bool {
	host = asciiLower(host)

	return isLoopbackHost(host) || (host != "" && developmentHosts[host])
}

// isLoopbackHost reports whether an ASCII-lowercased host is localhost, a name
// under .localhost (RFC 6761), or a loopback literal. The comparison is exact: a
// trailing dot, a suffix, or a lookalike is some other host. A name holds no colon
// and no percent sign: with one, the host is an IPv6 literal whose zone ends in
// .localhost, or an escape another parser may decode.
func isLoopbackHost(host string) bool {
	return host == "localhost" || host == "127.0.0.1" || host == "::1" ||
		(strings.HasSuffix(host, ".localhost") && !strings.ContainsAny(host, ":%"))
}

// asciiLower lowercases s in ASCII alone. strings.ToLower folds U+212A KELVIN
// SIGN to k, which would let a lookalike host match a listed one.
func asciiLower(s string) string {
	b := []byte(s)
	for i, c := range b {
		if 'A' <= c && c <= 'Z' {
			b[i] = c + 'a' - 'A'
		}
	}

	return string(b)
}

// redactURL is how a URL appears in an error or a log line: its scheme, host,
// and path. Userinfo, the query, and the fragment are dropped, since an Action
// Cable URL often carries a token in its query. A URL that doesn't parse is
// named by that fact alone.
func redactURL(rawURL string) string {
	endpoint, err := url.Parse(rawURL)
	if err != nil || endpoint.Host == "" {
		return "(unparseable URL)"
	}

	return (&url.URL{Scheme: endpoint.Scheme, Host: endpoint.Host, Path: endpoint.Path, RawPath: endpoint.RawPath}).String()
}
