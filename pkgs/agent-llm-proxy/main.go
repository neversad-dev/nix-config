package main

import (
	"bytes"
	"crypto/tls"
	"errors"
	"flag"
	"fmt"
	"io"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	upstreamPath = "/api/v1/chat/completions"
	requestPath  = "/api/v1/chat/completions"
	maxBodyBytes = 8 << 20
	maxInFlight  = 16
)

// Fixed upstream origin: no flag, header or environment variable overrides it.
// Tests reassign it to a local TLS server.
var upstreamOrigin = "https://openrouter.ai"

type proxy struct {
	keyFile string
	client  *http.Client
	active  chan struct{}

	// Guards the deduplicated credential-failure log line. The message is a
	// sanitized error class; key bytes never reach it.
	keyErrMu   sync.Mutex
	lastKeyErr string
}

func main() {
	socketPath := flag.String("socket", "", "host UNIX socket path")
	keyFile := flag.String("key-file", "", "runtime path to the OpenRouter API key")
	flag.Parse()

	if *socketPath == "" || *keyFile == "" || flag.NArg() != 0 {
		fmt.Fprintln(os.Stderr, "agent-llm-proxy: --socket and --key-file are required")
		os.Exit(2)
	}

	listener, err := listenUnix(*socketPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, "agent-llm-proxy: could not prepare the private socket")
		os.Exit(1)
	}
	defer func() {
		_ = listener.Close()
		_ = os.Remove(*socketPath)
	}()

	p := newProxy(*keyFile, newUpstreamClient())
	server := &http.Server{
		Handler:           p,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       120 * time.Second,
		MaxHeaderBytes:    32 << 10,
	}
	if err := server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		fmt.Fprintln(os.Stderr, "agent-llm-proxy: server stopped unexpectedly")
		os.Exit(1)
	}
}

// newProxy builds the request handler. The client must verify upstream TLS
// certificates; callers only override it in tests.
func newProxy(keyFile string, client *http.Client) *proxy {
	return &proxy{
		keyFile: keyFile,
		client:  client,
		active:  make(chan struct{}, maxInFlight),
	}
}

func newUpstreamClient() *http.Client {
	transport := &http.Transport{
		Proxy:                 nil,
		TLSClientConfig:       &tls.Config{MinVersion: tls.VersionTLS12},
		TLSHandshakeTimeout:   10 * time.Second,
		ResponseHeaderTimeout: 120 * time.Second,
		IdleConnTimeout:       90 * time.Second,
		MaxIdleConns:          maxInFlight,
		MaxIdleConnsPerHost:   maxInFlight,
		MaxConnsPerHost:       maxInFlight,
	}
	return &http.Client{
		Transport: transport,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
}

func listenUnix(path string) (net.Listener, error) {
	if !filepath.IsAbs(path) {
		return nil, errors.New("socket path must be absolute")
	}
	path = filepath.Clean(path)
	parent := filepath.Dir(path)
	if err := os.MkdirAll(parent, 0700); err != nil {
		return nil, err
	}
	info, err := os.Lstat(parent)
	if err != nil {
		return nil, err
	}
	if info.Mode()&os.ModeSymlink != 0 || !info.IsDir() {
		return nil, errors.New("socket parent must be a real directory")
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	if !ok || int(stat.Uid) != os.Getuid() {
		return nil, errors.New("socket parent must be owned by the current user")
	}
	if err := os.Chmod(parent, 0700); err != nil {
		return nil, err
	}

	if info, err := os.Lstat(path); err == nil {
		if info.Mode()&os.ModeSymlink != 0 || info.Mode()&os.ModeSocket == 0 {
			return nil, errors.New("refusing to replace a non-socket path")
		}
		stat, ok := info.Sys().(*syscall.Stat_t)
		if !ok || int(stat.Uid) != os.Getuid() {
			return nil, errors.New("existing socket is not owned by the current user")
		}
		if err := os.Remove(path); err != nil {
			return nil, err
		}
	} else if !os.IsNotExist(err) {
		return nil, err
	}

	listener, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	// Apple container forwards a host UNIX socket over vsock, but the guest
	// socket inode carries these mode bits. The containing host directory is
	// 0700, so other host users cannot reach this world-writable socket path.
	if err := os.Chmod(path, 0666); err != nil {
		_ = listener.Close()
		_ = os.Remove(path)
		return nil, err
	}
	return listener, nil
}

func (p *proxy) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != requestPath {
		writeError(w, http.StatusNotFound, "not_found", "route not available")
		return
	}
	if r.Method != http.MethodPost {
		w.Header().Set("Allow", http.MethodPost)
		writeError(w, http.StatusMethodNotAllowed, "method_not_allowed", "method not allowed")
		return
	}
	mediaType, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if err != nil || mediaType != "application/json" {
		writeError(w, http.StatusUnsupportedMediaType, "unsupported_media_type", "expected application/json")
		return
	}
	if r.ContentLength > maxBodyBytes {
		writeError(w, http.StatusRequestEntityTooLarge, "request_too_large", "request body exceeds the configured limit")
		return
	}

	select {
	case p.active <- struct{}{}:
		defer func() { <-p.active }()
	default:
		writeError(w, http.StatusServiceUnavailable, "busy", "proxy concurrency limit reached")
		return
	}

	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBodyBytes))
	if err != nil {
		var maxErr *http.MaxBytesError
		if errors.As(err, &maxErr) {
			writeError(w, http.StatusRequestEntityTooLarge, "request_too_large", "request body exceeds the configured limit")
			return
		}
		writeError(w, http.StatusBadRequest, "invalid_request", "request body could not be read")
		return
	}

	key, err := readKey(p.keyFile)
	if err != nil {
		p.reportKeyError(err)
		writeError(w, http.StatusServiceUnavailable, "credential_unavailable", "inference credential unavailable")
		return
	}
	p.clearKeyError()

	target, err := url.Parse(upstreamOrigin + upstreamPath)
	if err != nil {
		writeError(w, http.StatusBadGateway, "upstream_unavailable", "inference service unavailable")
		return
	}
	upstreamRequest, err := http.NewRequestWithContext(r.Context(), http.MethodPost, target.String(), bytes.NewReader(body))
	if err != nil {
		writeError(w, http.StatusBadGateway, "upstream_unavailable", "inference service unavailable")
		return
	}
	upstreamRequest.Header.Set("Authorization", "Bearer "+key)
	upstreamRequest.Header.Set("Content-Type", "application/json")
	upstreamRequest.Header.Set("User-Agent", "agent-llm-proxy")
	if accept := r.Header.Get("Accept"); accept != "" {
		upstreamRequest.Header.Set("Accept", accept)
	}

	response, err := p.client.Do(upstreamRequest)
	if err != nil {
		if r.Context().Err() != nil {
			return
		}
		writeError(w, http.StatusBadGateway, "upstream_unavailable", "inference service unavailable")
		return
	}
	defer response.Body.Close()
	if response.StatusCode >= 300 && response.StatusCode < 400 {
		writeError(w, http.StatusBadGateway, "upstream_unavailable", "inference service unavailable")
		return
	}

	for _, header := range []string{"Content-Type", "Cache-Control", "Retry-After"} {
		if value := response.Header.Get(header); value != "" {
			w.Header().Set(header, value)
		}
	}
	w.WriteHeader(response.StatusCode)
	streamResponse(w, response.Body)
}

// reportKeyError writes one sanitized stderr line per distinct credential
// failure so a broken secret is visible in the service log without spamming it.
func (p *proxy) reportKeyError(err error) {
	message := err.Error()
	p.keyErrMu.Lock()
	defer p.keyErrMu.Unlock()
	if message == p.lastKeyErr {
		return
	}
	p.lastKeyErr = message
	fmt.Fprintf(os.Stderr, "agent-llm-proxy: credential unavailable: %s\n", message)
}

func (p *proxy) clearKeyError() {
	p.keyErrMu.Lock()
	defer p.keyErrMu.Unlock()
	p.lastKeyErr = ""
}

func readKey(path string) (string, error) {
	contents, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	key := strings.TrimSpace(string(contents))
	if key == "" || len(key) > 4096 {
		return "", errors.New("credential is empty or too large")
	}
	for _, b := range []byte(key) {
		if b < 0x21 || b > 0x7e {
			return "", errors.New("credential contains invalid characters")
		}
	}
	return key, nil
}

func streamResponse(w http.ResponseWriter, body io.Reader) {
	flusher, canFlush := w.(http.Flusher)
	buffer := make([]byte, 32<<10)
	for {
		n, err := body.Read(buffer)
		if n > 0 {
			if _, writeErr := w.Write(buffer[:n]); writeErr != nil {
				return
			}
			if canFlush {
				flusher.Flush()
			}
		}
		if err != nil {
			return
		}
	}
}

func writeError(w http.ResponseWriter, status int, code, message string) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_, _ = fmt.Fprintf(w, `{"error":{"type":%q,"message":%q}}`, code, message)
}
