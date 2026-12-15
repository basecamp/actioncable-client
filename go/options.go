package actioncable

import (
	"context"
	"net/http"
	"slices"
	"time"
)

// An Option configures a client.
type Option func(*Client)

// WithTransport swaps the network handler. The default is WebSocketTransport.
func WithTransport(transport Transport) Option {
	return func(c *Client) { c.transport = transport }
}

// WithProtocols sets the protocols offered during the handshake, most preferred
// first, replacing the default of V1JSON. The server picks one of them and the
// client speaks it for the rest of the connection.
func WithProtocols(protocols ...Protocol) Option {
	return func(c *Client) { c.protocols = slices.Clone(protocols) }
}

// WithAdditionalProtocols offers protocols ahead of the ones already there, so
// preferring a new protocol doesn't mean restating the ones to fall back to.
func WithAdditionalProtocols(protocols ...Protocol) Option {
	return func(c *Client) { c.protocols = append(slices.Clone(protocols), c.protocols...) }
}

// WithHeader sets the headers sent on the upgrade request. An Action Cable server
// authorizes that request, so this is where a session cookie or a bearer token
// goes.
func WithHeader(header http.Header) Option {
	return func(c *Client) { c.header = header.Clone() }
}

// WithHeaderFunc sets the headers the same way WithHeader does, except that it is
// asked on every dial rather than once. A client reconnects on its own for as long
// as it runs, which is longer than a credential that expires lives, and a reconnect
// carrying the token the first dial used would be turned down for good. What this
// returns is laid over the headers already set, so an Origin or a token given with
// WithHeader survives.
//
// An error turns down that dial, and the client tries again on its backoff. A
// Connect that runs out of time or attempts meanwhile reports the error alongside
// its own, so a credential that can't be built doesn't hide behind a deadline.
func WithHeaderFunc(build func(ctx context.Context) (http.Header, error)) Option {
	return func(c *Client) { c.headerFunc = build }
}

// WithStopOnError sets a predicate for connection errors that retrying cannot
// repair. It sees header, dial, and established-connection failures. When it
// returns true, the client stops with that error instead of reconnecting. The
// predicate can use errors.Is or errors.As to recognize a wrapped application
// error. It runs synchronously in the connection loop and must return promptly.
func WithStopOnError(stop func(error) bool) Option {
	return func(c *Client) { c.stopOnError = stop }
}

// WithDevelopmentHosts names hosts the client may send a Cookie or an
// Authorization header to over plain ws:// or http://, the way it already may
// to localhost: for a development server reached by a LAN name, e.g.
//
//	actioncable.WithDevelopmentHosts("cable.myapp.test")
//
// Set it only in development builds. It is code-only by design: there is no
// environment variable for it. Each entry is a bare host, matched exactly and
// without regard to ASCII case against the URL's host, whatever the port: no
// scheme, port, path, userinfo, or wildcard, and a listed host does not admit
// its subdomains. An entry that isn't a bare host matches nothing. Repeated
// options add to the set.
func WithDevelopmentHosts(hosts ...string) Option {
	return func(c *Client) {
		if c.developmentHosts == nil {
			c.developmentHosts = map[string]bool{}
		}
		for _, host := range hosts {
			c.developmentHosts[asciiLower(host)] = true
		}
	}
}

// WithCookie is shorthand for sending one Cookie header.
func WithCookie(cookie string) Option {
	return func(c *Client) { c.setHeader("Cookie", cookie) }
}

// WithOrigin sets the Origin header. Rails checks it unless the server disables
// request forgery protection.
func WithOrigin(origin string) Option {
	return func(c *Client) { c.setHeader("Origin", origin) }
}

func (c *Client) setHeader(name, value string) {
	if c.header == nil {
		c.header = http.Header{}
	}
	c.header.Set(name, value)
}

// WithLogger sends the client's chatter — dropped messages, failed connections,
// retries — somewhere. Nothing is logged by default.
func WithLogger(logger Logger) Option {
	return func(c *Client) { c.logger = logger }
}

// WithStaleAfter sets how long a connection may go without a frame before it
// counts as dead. The server beats every three seconds; the default is six, so
// two missed beats.
func WithStaleAfter(after time.Duration) Option {
	return func(c *Client) { c.staleAfter = after }
}

// WithBackoff sets the reconnect delay. It starts at initial, doubles per failed
// attempt up to longest, and is spread with jitter. Defaults to a second and
// half a minute.
func WithBackoff(initial, longest time.Duration) Option {
	return func(c *Client) {
		c.initialBackoff = initial
		c.longestBackoff = longest
	}
}

// WithMaxAttempts caps how many connection attempts may fail in a row before the
// client stops with ErrGaveUp. A welcome resets the count, so it bounds an outage
// rather than the client's lifetime. Zero, the default, keeps trying until Close.
func WithMaxAttempts(attempts int) Option {
	return func(c *Client) { c.maxAttempts = attempts }
}

// WithSubscribeRetry sets how often an unconfirmed subscribe command is resent.
// Defaults to half a second, like the JavaScript client's guarantor.
func WithSubscribeRetry(retry time.Duration) Option {
	return func(c *Client) { c.subscribeRetry = retry }
}

// WithMessageBuffer sets how many messages a subscription buffers before it
// starts dropping them. Defaults to 64.
func WithMessageBuffer(messages int) Option {
	return func(c *Client) { c.messageBuffer = messages }
}

// A SubscriptionOption configures a subscription. Callbacks run on their own
// goroutine, one at a time, in the order the events happened, so Close,
// Subscribe, and Unsubscribe all work from inside one. The last of them has
// returned by the time Messages closes.
type SubscriptionOption func(*Subscription)

// OnConnected is called every time the server confirms the subscription,
// including after a reconnect — which is what reconnected reports.
func OnConnected(callback func(reconnected bool)) SubscriptionOption {
	return func(s *Subscription) { s.onConnected = callback }
}

// OnDisconnected is called when the connection drops, with whether the client
// intends to dial again.
func OnDisconnected(callback func(willReconnect bool)) SubscriptionOption {
	return func(s *Subscription) { s.onDisconnected = callback }
}

// OnRejected is called when the channel rejects the subscription.
func OnRejected(callback func()) SubscriptionOption {
	return func(s *Subscription) { s.onRejected = callback }
}
