package main

import (
	"context"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"time"
)

func proxy(allowed map[string]bool) http.Handler {
	slots := make(chan struct{}, 32)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodConnect || r.RequestURI != r.Host || r.ContentLength != 0 || len(r.TransferEncoding) != 0 {
			http.Error(w, "CONNECT required", http.StatusBadRequest)
			return
		}
		select {
		case slots <- struct{}{}:
			defer func() { <-slots }()
		default:
			http.Error(w, "too many tunnels", http.StatusServiceUnavailable)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
		defer cancel()
		endpoint, err := destination(ctx, r.Host, allowed, net.DefaultResolver)
		if err != nil {
			http.Error(w, "destination denied", http.StatusForbidden)
			return
		}
		upstream, err := (&net.Dialer{}).DialContext(ctx, "tcp4", endpoint)
		if err != nil {
			http.Error(w, "destination unavailable", http.StatusBadGateway)
			return
		}
		defer upstream.Close()
		client, buffer, err := http.NewResponseController(w).Hijack()
		if err != nil {
			return
		}
		defer client.Close()
		deadline := time.Now().Add(10 * time.Minute)
		if client.SetDeadline(deadline) != nil || upstream.SetDeadline(deadline) != nil {
			return
		}
		if _, err := buffer.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
			return
		}
		if buffer.Flush() != nil {
			return
		}
		done := make(chan struct{})
		go func() {
			defer close(done)
			_, _ = io.Copy(upstream, buffer.Reader)
			_ = upstream.(*net.TCPConn).CloseWrite()
		}()
		_, _ = io.Copy(client, upstream)
		_ = client.Close()
		_ = upstream.Close()
		<-done
	})
}

func main() {
	socket := flag.String("socket", "", "Unix socket in a private session directory")
	hosts := flag.String("allow", "", "comma-separated exact DNS names")
	flag.Parse()
	if *socket == "" || *hosts == "" || flag.NArg() != 0 {
		flag.Usage()
		os.Exit(2)
	}
	allowed := make(map[string]bool)
	for _, host := range strings.Split(*hosts, ",") {
		allowed[strings.ToLower(host)] = true
	}
	listener, err := net.Listen("unix", *socket)
	if err != nil {
		log.Fatal(err)
	}
	defer listener.Close()
	// The launcher owns the private parent directory. Mode bits also apply
	// to the forwarded guest socket, whose user differs from the host user.
	if err := os.Chmod(*socket, 0666); err != nil {
		log.Print(err)
		return
	}
	server := http.Server{Handler: proxy(allowed), ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 5 * time.Second, MaxHeaderBytes: 8192}
	log.Print(server.Serve(listener))
}
