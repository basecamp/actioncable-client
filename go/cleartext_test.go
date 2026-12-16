package actioncable

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// connectOrRefuse connects a client and reports whether the transport was
// dialed, playing the welcome when it was.
func connectOrRefuse(t *testing.T, client *Client, transport *fakeTransport) (dialed bool, err error) {
	t.Helper()

	connecting := connect(client)
	select {
	case conn := <-transport.dialed:
		conn.welcome(t)
		return true, <-connecting
	case err := <-connecting:
		return false, err
	case <-time.After(wait):
		t.Fatal("Connect neither dialed nor returned")
		return false, nil
	}
}

func TestClientRefusesCredentialsOverCleartext(t *testing.T) {
	refused := []string{
		"ws://cable.example.com/cable",
		"http://cable.example.com/cable",
		"WS://cable.example.com/cable",
		"ws://localhost.evil.com/cable",
		"ws://localhost@evil.com/cable",
		`ws://evil.com\@localhost/cable`,
		`ws://localhost\@evil.com/cable`,
		"ws://127.0.0.1.evil.com/cable",
		"ws://localhost./cable",
		"ws://[::1].evil.com/cable",
		"ws://[2001:db8::1%25eth0.localhost]:3000/cable",
		"ws://evil.com%2F.localhost/cable",
		"ws://localhost.evil.com:3000/cable?host=localhost",
		"ws://localhost:bad port/cable",
	}
	for _, url := range refused {
		t.Run(url, func(t *testing.T) {
			transport := newFakeTransport()
			client := New(url, WithTransport(transport), WithLogger(testLogger(t)), WithCookie("session=secret"))
			t.Cleanup(func() { client.Close() })

			dialed, err := connectOrRefuse(t, client, transport)
			assert.False(t, dialed, "expected no dial")
			assert.ErrorIs(t, err, ErrCleartextCredentials)
		})
	}
}

func TestClientSendsCredentialsOverCleartextToLoopback(t *testing.T) {
	allowed := []string{
		"ws://localhost/cable",
		"ws://localhost:3000/cable",
		"ws://LOCALHOST:3000/cable",
		"http://localhost:3000/cable",
		"ws://127.0.0.1:3000/cable",
		"ws://[::1]:3000/cable",
		"ws://app.localhost/cable",
		"ws://user@localhost/cable",
		"wss://cable.example.com/cable",
		"https://cable.example.com/cable",
	}
	for _, url := range allowed {
		t.Run(url, func(t *testing.T) {
			transport := newFakeTransport()
			client := New(url, WithTransport(transport), WithLogger(testLogger(t)), WithCookie("session=secret"))
			t.Cleanup(func() { client.Close() })

			dialed, err := connectOrRefuse(t, client, transport)
			assert.True(t, dialed, "expected a dial")
			assert.NoError(t, err)
			assert.Equal(t, "session=secret", transport.dialedWith().Header.Get("Cookie"))
		})
	}
}

func TestClientDialsCleartextWithoutCredentials(t *testing.T) {
	transport := newFakeTransport()
	client := New("ws://cable.example.com/cable", WithTransport(transport), WithLogger(testLogger(t)),
		WithHeader(http.Header{"Cookie": {""}, "X-Trace": {"1"}}))
	t.Cleanup(func() { client.Close() })

	dialed, err := connectOrRefuse(t, client, transport)
	assert.True(t, dialed, "expected a dial: an empty Cookie is no credential")
	assert.NoError(t, err)
}

func TestClientRefusesEveryCredentialHeaderOverCleartext(t *testing.T) {
	options := map[string]Option{
		"Cookie":                  WithCookie("session=secret"),
		"Authorization":           WithHeader(http.Header{"Authorization": {"Bearer secret"}}),
		"lowercase cookie":        WithHeader(http.Header{"cookie": {"session=secret"}}),
		"lowercase authorization": WithHeader(http.Header{"authorization": {"Bearer secret"}}),
		"from a header func": WithHeaderFunc(func(context.Context) (http.Header, error) {
			return http.Header{"Authorization": {"Bearer secret"}}, nil
		}),
	}
	for name, option := range options {
		t.Run(name, func(t *testing.T) {
			transport := newFakeTransport()
			client := New("ws://cable.example.com/cable", WithTransport(transport), WithLogger(testLogger(t)), option)
			t.Cleanup(func() { client.Close() })

			dialed, err := connectOrRefuse(t, client, transport)
			assert.False(t, dialed, "expected no dial")
			assert.ErrorIs(t, err, ErrCleartextCredentials)
		})
	}
}

func TestClientSendsCredentialsOverCleartextToADevelopmentHost(t *testing.T) {
	cases := map[string]bool{
		"ws://cable.myapp.test/cable":           true,
		"ws://CABLE.MyApp.Test:3000/cable":      true,
		"http://cable.myapp.test/cable":         true,
		"ws://x.cable.myapp.test/cable":         false,
		"ws://cable.myapp.test.evil.com/cable":  false,
		"ws://cable.myapp.test@evil.test/cable": false,
		"ws://cable.myapp.test./cable":          false,
		"ws://other.test/cable":                 false,
		// U+212A KELVIN SIGN lowercases to k outside ASCII.
		"ws://Kamal.test/cable":         false,
		"ws://%E2%84%AAamal.test/cable": false,
	}
	for url, allowed := range cases {
		t.Run(url, func(t *testing.T) {
			transport := newFakeTransport()
			client := New(url, WithTransport(transport), WithLogger(testLogger(t)), WithCookie("session=secret"),
				WithDevelopmentHosts("cable.myapp.test"), WithDevelopmentHosts("kamal.test"))
			t.Cleanup(func() { client.Close() })

			dialed, err := connectOrRefuse(t, client, transport)
			assert.Equal(t, allowed, dialed)
			if allowed {
				assert.NoError(t, err)
			} else {
				assert.ErrorIs(t, err, ErrCleartextCredentials)
			}
		})
	}
}

func TestClientLogsTheURLWithoutItsQueryOrUserinfo(t *testing.T) {
	var mu sync.Mutex
	var lines []string
	logger := LoggerFunc(func(format string, args ...any) {
		mu.Lock()
		defer mu.Unlock()
		lines = append(lines, fmt.Sprintf(format, args...))
	})

	transport := newFakeTransport()
	transport.failNextDial(errors.New("connection refused"))
	client := New("wss://user:SECRET-PASSWORD@cable.example.com/cable?token=SECRET-TOKEN#SECRET-FRAGMENT",
		WithTransport(transport), WithLogger(logger), WithBackoff(time.Millisecond, time.Millisecond))
	t.Cleanup(func() { client.Close() })

	connecting := connect(client)
	transport.accept(t).welcome(t)
	require.NoError(t, <-connecting, "Connect")

	mu.Lock()
	defer mu.Unlock()
	require.NotEmpty(t, lines, "expected the failed dial to be logged")
	logged := strings.Join(lines, "\n")
	assert.Contains(t, logged, "wss://cable.example.com/cable")
	assert.NotContains(t, logged, "SECRET")
}

func TestRedactURLKeepsTheOriginAndPathOnly(t *testing.T) {
	cases := map[string]string{
		"wss://cable.example.com/cable":                                 "wss://cable.example.com/cable",
		"wss://user:pass@cable.example.com:8443/cable?token=t#fragment": "wss://cable.example.com:8443/cable",
		"ws://[::1]:3000/cable?token=t":                                 "ws://[::1]:3000/cable",
		"ws://cable.example.com:bad port/?token=t":                      "(unparseable URL)",
	}
	for url, redacted := range cases {
		assert.Equal(t, redacted, redactURL(url), url)
	}
}
