package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"io"
	"log"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"time"
	"unicode"
	"unicode/utf8"
)

const source = "herdr:sandbox-pi"
const maxLine = 8192
const report = "pane.report_agent"
const session = "pane.report_agent_session"

var identifier = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_.:-]{0,159}$`)

type request struct {
	ID     string `json:"id"`
	Method string `json:"method"`
	Params params `json:"params"`
}

type params struct {
	Pane    string `json:"pane_id"`
	Source  string `json:"source,omitempty"`
	Agent   string `json:"agent,omitempty"`
	State   string `json:"state,omitempty"`
	Message string `json:"message,omitempty"`
	Session string `json:"agent_session_id,omitempty"`
	Seq     uint64 `json:"seq,omitempty"`
}

func filter(line []byte, pane string, now time.Time) (request, bool) {
	var in request
	if !utf8.Valid(line) || json.Unmarshal(line, &in) != nil || !identifier.MatchString(in.ID) || in.Params.Pane != pane {
		return request{}, false
	}
	p := in.Params
	if (p.Session != "" && !identifier.MatchString(p.Session)) || len(p.Message) > 256 {
		return request{}, false
	}
	for _, r := range p.Message {
		if unicode.IsControl(r) || unicode.In(r, unicode.Cf) {
			return request{}, false
		}
	}
	// Preserve the extension's ordering without allowing a far-future sequence
	// to suppress subsequent reports from legitimate clients.
	if p.Seq != 0 && (p.Seq < uint64(now.Add(-2*time.Minute).UnixMicro()) || p.Seq > uint64(now.Add(5*time.Second).UnixMicro())) {
		return request{}, false
	}
	out := request{ID: in.ID, Method: in.Method, Params: params{Pane: pane, Source: source, Agent: "pi", Session: p.Session, Seq: p.Seq}}
	switch in.Method {
	case report:
		switch p.State {
		case "working", "blocked", "idle":
		default:
			return request{}, false
		}
		out.Params.State, out.Params.Message = p.State, p.Message
	case session:
		if p.Session == "" {
			return request{}, false
		}
	default:
		return request{}, false
	}
	return out, true
}

func readLine(r io.Reader) ([]byte, error) {
	return bufio.NewReaderSize(r, maxLine).ReadSlice('\n')
}

func forward(path string, out request) bool {
	c, err := net.DialTimeout("unix", path, 400*time.Millisecond)
	if err != nil {
		return false
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(700 * time.Millisecond))
	if json.NewEncoder(c).Encode(out) != nil {
		return false
	}
	line, err := readLine(c)
	var reply struct {
		ID     string          `json:"id"`
		Result json.RawMessage `json:"result"`
		Error  json.RawMessage `json:"error"`
	}
	return err == nil && json.Unmarshal(line, &reply) == nil && reply.ID == out.ID && reply.Result != nil && reply.Error == nil
}

func handle(c net.Conn, pane string, send func(request) bool) {
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(1400 * time.Millisecond))
	line, err := readLine(c)
	if err != nil {
		return
	}
	out, ok := filter(line, pane, time.Now())
	if !ok {
		_, _ = io.WriteString(c, "{\"ok\":false,\"error\":\"denied\"}\n")
		return
	}
	_ = json.NewEncoder(c).Encode(struct {
		ID string `json:"id"`
		Ok bool   `json:"ok"`
	}{out.ID, send(out)})
}

func run(socket, upstream, pane string) error {
	// The launcher creates a fresh private directory; never unlink a path
	// outside that directory or follow a symlink when recovering from a crash.
	dir, err := os.Lstat(filepath.Dir(socket))
	if err != nil || !dir.IsDir() || dir.Mode().Perm() != 0700 || !filepath.IsAbs(socket) || !filepath.IsAbs(upstream) || !identifier.MatchString(pane) {
		return os.ErrInvalid
	}
	if old, err := os.Lstat(socket); err == nil {
		if old.Mode()&os.ModeSocket == 0 {
			return os.ErrInvalid
		}
		if err := os.Remove(socket); err != nil {
			return err
		}
	} else if !os.IsNotExist(err) {
		return err
	}
	l, err := net.Listen("unix", socket)
	if err != nil {
		return err
	}
	defer l.Close()
	if err := os.Chmod(socket, 0666); err != nil {
		return err
	}
	// One frame per connection, at most eight simultaneous connections and a
	// shared burst-16 / 20-per-second budget (including rejected frames).
	slots := make(chan struct{}, 8)
	tokens, last := 16.0, time.Now()
	for {
		c, err := l.Accept()
		if err != nil {
			return err
		}
		now := time.Now()
		tokens = min(16, tokens+now.Sub(last).Seconds()*20)
		last = now
		if tokens < 1 {
			c.Close()
			continue
		}
		tokens--
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				handle(c, pane, func(r request) bool { return forward(upstream, r) })
			}()
		default:
			c.Close()
		}
	}
}

func main() {
	socket := flag.String("socket", "", "guest-facing socket path in a private runtime directory")
	upstream := flag.String("upstream", "", "trusted Herdr socket path")
	pane := flag.String("pane", "", "trusted Herdr pane ID")
	release := flag.Bool("release", false, "release the trusted pane on launcher exit")
	flag.Parse()
	if *release {
		if !filepath.IsAbs(*upstream) || !identifier.MatchString(*pane) || !forward(*upstream, request{
			ID: "sandbox-release", Method: "pane.release_agent",
			Params: params{Pane: *pane, Source: source, Agent: "pi"},
		}) {
			os.Exit(1)
		}
		return
	}
	if err := run(*socket, *upstream, *pane); err != nil {
		log.Fatal("Herdr relay could not serve its socket")
	}
}
