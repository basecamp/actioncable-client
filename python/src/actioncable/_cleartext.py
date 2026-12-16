"""Keeping credentials off cleartext connections, and URLs out of messages.

Go reads a URL with ``net/url``, which refuses a malformed authority. Python's
``urlsplit`` is looser: it accepts a port that isn't a number until ``.port``
is read, and ``.hostname`` lowercases with ``str.lower``, which folds U+212A
KELVIN SIGN to ``k``. :func:`authority` reads the host and port out of the
netloc itself, and refuses a port that isn't digits and anything after an
IPv6 literal's bracket but a port. It is no full ``net/url``: what the
built-in transport dials is the host it checked.
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping
from typing import NamedTuple
from urllib.parse import SplitResult, urlsplit

from .errors import CleartextCredentialsError

# The request headers that carry who the caller is. The client refuses to send
# any of them over a cleartext connection to a host that isn't loopback or a
# development host.
_CREDENTIAL_HEADERS = frozenset({"cookie", "authorization"})

_ASCII_LOWER = str.maketrans("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz")


class Authority(NamedTuple):
    """A URL's scheme and the host and port of its authority, as written:
    brackets stripped from an IPv6 literal, ``port`` empty when the URL gives
    none, and ``path`` what follows the authority."""

    scheme: str
    host: str
    port: str
    path: str

    @property
    def host_port(self) -> str:
        """host[:port] as a Host or Origin header carries it, the IPv6 literal
        bracketed again, and nothing of the userinfo."""
        host = f"[{self.host}]" if ":" in self.host else self.host

        return f"{host}:{self.port}" if self.port else host


def authority(url: str) -> Authority | None:
    """The parts of ``url`` a dial or a message needs, or ``None`` when it
    doesn't parse or names no host.

    A bracketed host must be followed by nothing or by ``:port``, and a port
    must be digits within range, as ``net/url`` has it.
    """
    try:
        return authority_of(urlsplit(url))
    except ValueError:
        return None


def authority_of(endpoint: SplitResult) -> Authority | None:
    """:func:`authority` for a URL already split."""
    try:
        # Reading it is what validates it: out of range, or not a number,
        # raises.
        endpoint.port  # noqa: B018
    except ValueError:
        return None

    # A backslash or a control character in the authority is read as a path
    # separator, or dropped, by WHATWG-style parsers a custom transport may
    # use, so the host after it may not be the one they dial.
    if any(char == "\\" or ord(char) < 0x21 or ord(char) == 0x7F for char in endpoint.netloc):
        return None

    host_port = endpoint.netloc.rpartition("@")[2]
    if host_port.startswith("["):
        host, closed, rest = host_port[1:].partition("]")
        if not closed or (rest and not rest.startswith(":")):
            return None
        port = rest[1:]
    else:
        host, _, port = host_port.partition(":")

    if not host or not (port == "" or port.isascii() and port.isdigit()):
        return None
    else:
        return Authority(endpoint.scheme, host, port, endpoint.path)


def check_cleartext_credentials(url: str, headers: Mapping[str, str], development_hosts: frozenset[str]) -> None:
    """Refuse a dial that would put a credential header on the wire in
    cleartext: a ws:// or http:// URL whose host is neither loopback nor one
    ``development_hosts`` lists.

    A URL that doesn't parse is refused too when it would carry a credential,
    since nothing shows it is safe and a custom transport may read it more
    loosely than this does. wss://, https://, and a request carrying no
    credential pass.
    """
    if _carries_credentials(headers) and not _permits_credentials(url, development_hosts):
        raise CleartextCredentialsError()


def development_host_set(hosts: str | Iterable[str]) -> frozenset[str]:
    """Each entry ASCII-lowercased, unvalidated: one that isn't a bare host
    simply matches nothing. A bare string is one host, not its letters."""
    listed = [hosts] if isinstance(hosts, str) else hosts

    return frozenset(ascii_lower(host) for host in listed)


def _permits_credentials(url: str, development_hosts: frozenset[str]) -> bool:
    endpoint = authority(url)

    if endpoint is None:
        return False

    scheme = ascii_lower(endpoint.scheme)
    if scheme in ("wss", "https"):
        return True
    elif scheme in ("ws", "http"):
        return _permits_cleartext_host(endpoint.host, development_hosts)
    else:
        return False


def _carries_credentials(headers: Mapping[str, str]) -> bool:
    """Whether a credential header is set to anything but empty. Names are
    compared without regard to case, since a mapping built by hand needn't be
    a :class:`~actioncable.headers.Headers`."""
    return any(ascii_lower(name) in _CREDENTIAL_HEADERS and value for name, value in headers.items())


def _permits_cleartext_host(host: str, development_hosts: frozenset[str]) -> bool:
    host = ascii_lower(host)

    return _is_loopback_host(host) or host in development_hosts


def _is_loopback_host(host: str) -> bool:
    """Whether an ASCII-lowercased host is localhost, a name under .localhost
    (RFC 6761), or a loopback literal. The comparison is exact: a trailing dot,
    a suffix, or a lookalike is some other host. A name holds no colon and no
    percent sign: with one, the host is an IPv6 literal whose zone ends in
    .localhost, or an escape another parser may decode."""
    return host in ("localhost", "127.0.0.1", "::1") or (
        host.endswith(".localhost") and ":" not in host and "%" not in host
    )


def ascii_lower(text: str) -> str:
    """Lowercase A-Z alone. ``str.lower`` folds U+212A KELVIN SIGN to k, which
    would let a lookalike host match a listed one."""
    return text.translate(_ASCII_LOWER)


def redact_url(url: str) -> str:
    """How a URL appears in an error or a log line: its scheme, host, and path.

    Userinfo, the query, and the fragment are dropped, since an Action Cable
    URL often carries a token in its query. A URL that doesn't parse is named
    by that fact alone.
    """
    endpoint = authority(url)

    if endpoint is None:
        return "(unparseable URL)"
    else:
        return f"{endpoint.scheme}://{endpoint.host_port}{endpoint.path}"
