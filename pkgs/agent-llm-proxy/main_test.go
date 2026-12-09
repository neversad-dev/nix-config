package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func writeKey(t *testing.T, path, key string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(key+"\n"), 0600); err != nil {
		t.Fatalf("write key: %v", err)
	}
}

func testClient(ts *httptest.Server) *http.Client {
	pool := x509.NewCertPool()
	pool.AddCert(ts.Certificate())
	return &http.Client{
		Transport: &http.Transport{
			TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12},
		},
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}

func serveProxy(t *testing.T, p *proxy) (*httptest.Server, func()) {
	t.Helper()
	srv := httptest.NewServer(p)
	return srv, srv.Close
}

func post(t *testing.T, url, body string, headers map[string]string) *http.Response {
	t.Helper()
	req, err := http.NewRequest(http.MethodPost, url, strings.NewReader(body))
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	return resp
}

func readAll(t *testing.T, resp *http.Response) string {
	t.Helper()
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read body: %v", err)
	}
	return string(b)
}

// A client-supplied credential and extra headers never reach the upstream and
// the file credential is injected instead.
func TestInjectsKeyAndStripsClientCredentials(t *testing.T) {
	keyPath := filepath.Join(t.TempDir(), "key")
	writeKey(t, keyPath, "sk-or-real")

	type seen struct {
		path, method, auth, apiKey, cookie, body string
	}
	got := make(chan seen, 1)
	upstream := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		got <- seen{
			path:   r.URL.Path,
			method: r.Method,
			auth:   r.Header.Get("Authorization"),
			apiKey: r.Header.Get("X-Api-Key"),
			cookie: r.Header.Get("Cookie"),
			body:   string(body),
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"ok":true}`)
	}))
	defer upstream.Close()

	old := upstreamOrigin
	upstreamOrigin = upstream.URL
	defer func() { upstreamOrigin = old }()

	p := newProxy(keyPath, testClient(upstream))
	server, stop := serveProxy(t, p)
	defer stop()

	resp := post(t, server.URL+requestPath, `{"model":"openrouter/auto"}`,
		map[string]string{
			"Authorization": "Bearer sandbox-dummy",
			"X-Api-Key":     "sk-or-guest",
			"Cookie":        "session=guest",
		})
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d, body = %s", resp.StatusCode, readAll(t, resp))
	}
	readAll(t, resp)

	select {
	case s := <-got:
		if s.path != upstreamPath || s.method != http.MethodPost {
			t.Fatalf("upstream got %s %s", s.method, s.path)
		}
		if s.auth != "Bearer sk-or-real" {
			t.Fatalf("authorization = %q", s.auth)
		}
		if s.apiKey != "" || s.cookie != "" {
			t.Fatalf("client headers leaked: X-Api-Key=%q Cookie=%q", s.apiKey, s.cookie)
		}
		if s.body != `{"model":"openrouter/auto"}` {
			t.Fatalf("body = %q", s.body)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("upstream never received the request")
	}
}

func newTestProxy(t *testing.T, handler http.HandlerFunc) (*proxy, func()) {
	t.Helper()
	upstream := httptest.NewTLSServer(handler)
	old := upstreamOrigin
	upstreamOrigin = upstream.URL
	keyPath := filepath.Join(t.TempDir(), "key")
	writeKey(t, keyPath, "sk-or-real")
	p := newProxy(keyPath, testClient(upstream))
	return p, func() {
		upstreamOrigin = old
		upstream.Close()
	}
}

func TestOnlyApprovedRouteAndMethod(t *testing.T) {
	var upstreamHits int
	p, stop := newTestProxy(t, func(w http.ResponseWriter, _ *http.Request) {
		upstreamHits++
		w.WriteHeader(http.StatusOK)
	})
	defer stop()
	server, closeServer := serveProxy(t, p)
	defer closeServer()

	cases := []struct {
		name   string
		method string
		path   string
		ctype  string
		status int
	}{
		{"key endpoint", http.MethodPost, "/api/v1/key", "application/json", http.StatusNotFound},
		{"models endpoint", http.MethodGet, "/api/v1/models", "application/json", http.StatusNotFound},
		{"wrong method", http.MethodGet, requestPath, "application/json", http.StatusMethodNotAllowed},
		{"wrong content type", http.MethodPost, requestPath, "text/plain", http.StatusUnsupportedMediaType},
	}
	for _, tc := range cases {
		req, err := http.NewRequest(tc.method, server.URL+tc.path, strings.NewReader("{}"))
		if err != nil {
			t.Fatalf("%s: %v", tc.name, err)
		}
		req.Header.Set("Content-Type", tc.ctype)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatalf("%s: %v", tc.name, err)
		}
		body := readAll(t, resp)
		if resp.StatusCode != tc.status {
			t.Fatalf("%s: status = %d, want %d (%s)", tc.name, resp.StatusCode, tc.status, body)
		}
		if strings.Contains(body, "sk-or-real") {
			t.Fatalf("%s: response leaked the key: %s", tc.name, body)
		}
	}
	if upstreamHits != 0 {
		t.Fatalf("upstream received %d requests for rejected routes", upstreamHits)
	}
}

func TestDoesNotFollowRedirects(t *testing.T) {
	var followHits int
	p, stop := newTestProxy(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/elsewhere" {
			followHits++
			w.WriteHeader(http.StatusOK)
			return
		}
		http.Redirect(w, r, "/elsewhere", http.StatusTemporaryRedirect)
	})
	defer stop()
	server, closeServer := serveProxy(t, p)
	defer closeServer()

	resp := post(t, server.URL+requestPath, `{}`, nil)
	body := readAll(t, resp)
	if resp.StatusCode != http.StatusBadGateway {
		t.Fatalf("status = %d, body = %s", resp.StatusCode, body)
	}
	if followHits != 0 || strings.Contains(body, "elsewhere") {
		t.Fatal("proxy followed the upstream redirect")
	}
}

func TestRejectsUntrustedUpstreamTLS(t *testing.T) {
	upstream := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	defer upstream.Close()

	old := upstreamOrigin
	upstreamOrigin = upstream.URL
	defer func() { upstreamOrigin = old }()

	keyPath := filepath.Join(t.TempDir(), "key")
	writeKey(t, keyPath, "sk-or-real")
	// The default client trusts only real roots, so the test certificate fails
	// verification and the request must not succeed.
	p := newProxy(keyPath, newUpstreamClient())
	server, closeServer := serveProxy(t, p)
	defer closeServer()

	resp := post(t, server.URL+requestPath, `{}`, nil)
	body := readAll(t, resp)
	if resp.StatusCode != http.StatusBadGateway {
		t.Fatalf("status = %d, body = %s", resp.StatusCode, body)
	}
}

func TestKeyRotationAndMissingKey(t *testing.T) {
	keyPath := filepath.Join(t.TempDir(), "key")
	writeKey(t, keyPath, "sk-or-first")

	auths := make(chan string, 4)
	var hits int
	var mu sync.Mutex
	p, stop := newTestProxy(t, func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		hits++
		mu.Unlock()
		auths <- r.Header.Get("Authorization")
		w.WriteHeader(http.StatusOK)
	})
	defer stop()
	// Use our own key file path instead of the one created by newTestProxy.
	p.keyFile = keyPath
	server, closeServer := serveProxy(t, p)
	defer closeServer()

	resp := post(t, server.URL+requestPath, `{}`, nil)
	readAll(t, resp)
	if auth := <-auths; auth != "Bearer sk-or-first" {
		t.Fatalf("first authorization = %q", auth)
	}

	// Atomic replacement: reopening the path picks up a rotated key.
	replaced := keyPath + ".new"
	writeKey(t, replaced, "sk-or-second")
	if err := os.Rename(replaced, keyPath); err != nil {
		t.Fatalf("rotate: %v", err)
	}
	resp = post(t, server.URL+requestPath, `{}`, nil)
	readAll(t, resp)
	if auth := <-auths; auth != "Bearer sk-or-second" {
		t.Fatalf("rotated authorization = %q", auth)
	}

	// A missing credential fails closed without contacting the upstream.
	mu.Lock()
	before := hits
	mu.Unlock()
	if err := os.Remove(keyPath); err != nil {
		t.Fatalf("remove: %v", err)
	}
	resp = post(t, server.URL+requestPath, `{}`, nil)
	body := readAll(t, resp)
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, body = %s", resp.StatusCode, body)
	}
	if strings.Contains(body, "sk-or") || strings.Contains(body, keyPath) {
		t.Fatalf("error leaked credential details: %s", body)
	}
	mu.Lock()
	after := hits
	mu.Unlock()
	if after != before {
		t.Fatal("upstream was contacted without a credential")
	}

	// Empty and malformed credentials are rejected as well.
	for _, value := range []string{"", "   \n", "sk-or key\r\nX-Injected: 1"} {
		writeKey(t, keyPath, value)
		resp = post(t, server.URL+requestPath, `{}`, nil)
		body := readAll(t, resp)
		if resp.StatusCode != http.StatusServiceUnavailable {
			t.Fatalf("status for %q = %d, body = %s", value, resp.StatusCode, body)
		}
	}
}

func TestStreamsIncrementally(t *testing.T) {
	release := make(chan struct{})
	p, stop := newTestProxy(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		w.WriteHeader(http.StatusOK)
		_, _ = io.WriteString(w, "data: first\n\n")
		w.(http.Flusher).Flush()
		<-release
		_, _ = io.WriteString(w, "data: second\n\n")
	})
	defer stop()
	server, closeServer := serveProxy(t, p)
	defer closeServer()

	resp := post(t, server.URL+requestPath, `{}`, nil)
	defer resp.Body.Close()
	first := make([]byte, len("data: first\n\n"))
	if _, err := io.ReadFull(resp.Body, first); err != nil {
		t.Fatalf("read first chunk: %v", err)
	}
	if string(first) != "data: first\n\n" {
		t.Fatalf("first chunk = %q", first)
	}
	close(release)
	rest, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read rest: %v", err)
	}
	if string(rest) != "data: second\n\n" {
		t.Fatalf("rest = %q", rest)
	}
}

func TestCancellationPropagates(t *testing.T) {
	upstreamSawCancel := make(chan struct{}, 1)
	p, stop := newTestProxy(t, func(_ http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		// Never respond: only cancellation can end this request.
		<-r.Context().Done()
		upstreamSawCancel <- struct{}{}
	})
	defer stop()
	server, closeServer := serveProxy(t, p)
	defer closeServer()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, server.URL+requestPath, strings.NewReader("{}"))
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	done := make(chan struct{})
	go func() {
		defer close(done)
		if resp, err := http.DefaultClient.Do(req); err == nil {
			resp.Body.Close()
		}
	}()
	time.Sleep(100 * time.Millisecond)
	cancel()
	select {
	case <-upstreamSawCancel:
	case <-time.After(5 * time.Second):
		t.Fatal("upstream request was not cancelled with the client")
	}
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("proxy request did not return after cancellation")
	}
}

func TestRequestSizeAndConcurrencyBounds(t *testing.T) {
	p, stop := newTestProxy(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	defer stop()
	server, closeServer := serveProxy(t, p)
	defer closeServer()

	// Declared oversized body.
	big := strings.Repeat("a", maxBodyBytes+1)
	req, err := http.NewRequest(http.MethodPost, server.URL+requestPath, strings.NewReader(big))
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	body := readAll(t, resp)
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("status = %d, body = %s", resp.StatusCode, body)
	}

	// Streaming body without Content-Length.
	req, err = http.NewRequest(http.MethodPost, server.URL+requestPath, io.LimitReader(strings.NewReader(big), int64(len(big))))
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.ContentLength = -1
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	body = readAll(t, resp)
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("streamed status = %d, body = %s", resp.StatusCode, body)
	}

	// Saturate the in-flight bound; further requests are rejected.
	for i := 0; i < maxInFlight; i++ {
		p.active <- struct{}{}
	}
	resp = post(t, server.URL+requestPath, `{}`, nil)
	body = readAll(t, resp)
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("status = %d, body = %s", resp.StatusCode, body)
	}
	for i := 0; i < maxInFlight; i++ {
		<-p.active
	}
}

func TestListenUnixHardening(t *testing.T) {
	dir := t.TempDir()
	sock := filepath.Join(dir, "state", "llm.sock")

	listener, err := listenUnix(sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	info, err := os.Lstat(sock)
	if err != nil {
		t.Fatalf("stat socket: %v", err)
	}
	if info.Mode()&os.ModeSocket == 0 || info.Mode().Perm() != 0666 {
		t.Fatalf("socket mode = %v", info.Mode())
	}
	parent, err := os.Stat(filepath.Dir(sock))
	if err != nil {
		t.Fatalf("stat parent: %v", err)
	}
	if parent.Mode().Perm() != 0700 {
		t.Fatalf("parent mode = %v", parent.Mode())
	}
	_ = listener.Close()

	// A stale socket left by a previous instance is replaced.
	listener, err = listenUnix(sock)
	if err != nil {
		t.Fatalf("relisten: %v", err)
	}
	_ = listener.Close()

	// Anything that is not a socket is refused rather than deleted.
	regular := filepath.Join(dir, "state", "regular")
	if err := os.WriteFile(regular, []byte("keep"), 0600); err != nil {
		t.Fatalf("write: %v", err)
	}
	if _, err := listenUnix(regular); err == nil {
		t.Fatal("replaced a regular file")
	}
	if contents, err := os.ReadFile(regular); err != nil || string(contents) != "keep" {
		t.Fatalf("regular file was modified: %q, %v", contents, err)
	}

	// Symlinked socket directories are refused (they could redirect the socket
	// path somewhere the launcher does not own).
	realDir := filepath.Join(dir, "real")
	if err := os.Mkdir(realDir, 0700); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	linkDir := filepath.Join(dir, "link")
	if err := os.Symlink(realDir, linkDir); err != nil {
		t.Fatalf("symlink: %v", err)
	}
	if _, err := listenUnix(filepath.Join(linkDir, "llm.sock")); err == nil {
		t.Fatal("accepted a symlinked socket directory")
	}

	if _, err := listenUnix("relative/llm.sock"); err == nil {
		t.Fatal("accepted a relative socket path")
	}
}

func TestListenUnixReachable(t *testing.T) {
	p, stop := newTestProxy(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	defer stop()

	sock := filepath.Join(t.TempDir(), "rt", "llm.sock")
	listener, err := listenUnix(sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	server := &http.Server{Handler: p}
	go func() { _ = server.Serve(listener) }()
	defer func() { _ = server.Close() }()

	client := &http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "unix", sock)
		},
	}}
	req, err := http.NewRequest(http.MethodPost, "http://localhost"+requestPath, strings.NewReader("{}"))
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		t.Fatalf("do: %v", err)
	}
	readAll(t, resp)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status = %d", resp.StatusCode)
	}
}
