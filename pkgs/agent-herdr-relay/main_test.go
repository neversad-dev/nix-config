package main

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestReconstruction(t *testing.T) {
	for _, method := range []string{report, session} {
		line := `{"id":"pi:one","method":"` + method + `","params":{"pane_id":"pane-1","source":"untrusted","agent":"other","state":"blocked","message":"waiting","agent_session_id":"session-1","agent_session_path":"/untrusted","resume_argv":["ignored"],"unknown":true}}`
		out, ok := filter([]byte(line), "pane-1", time.Now())
		if !ok || out.Params.Session != "session-1" || out.Params.Source != source || out.Params.Agent != "pi" || out.Params.Pane != "pane-1" {
			t.Fatalf("unexpected result: %+v, %v", out, ok)
		}
		if method == report && (out.Params.State != "blocked" || out.Params.Message != "waiting") {
			t.Fatal("status not preserved")
		}
		if method == session && (out.Params.State != "" || out.Params.Message != "") {
			t.Fatal("state in session report")
		}
		wire, err := json.Marshal(out)
		if err != nil {
			t.Fatal(err)
		}
		for _, key := range []string{"resume_argv", "agent_session_path", "unknown", "untrusted"} {
			if strings.Contains(string(wire), key) {
				t.Fatalf("unexpected field %s", key)
			}
		}
	}
}

func TestDeniedFramesNeverForward(t *testing.T) {
	valid := `{"id":"one","method":"pane.report_agent","params":{"pane_id":"pane-1","state":"working"}}`
	for name, frame := range map[string]string{
		"pane mismatch":      strings.Replace(valid, "pane-1", "pane-2", 1),
		"pane command":       strings.Replace(valid, report, "pane.send_text", 1),
		"release":            strings.Replace(valid, report, "pane.release_agent", 1),
		"unknown":            strings.Replace(valid, report, "other", 1),
		"bad state":          strings.Replace(valid, "working", "unknown", 1),
		"malformed":          `{broken`,
		"oversize":           strings.Repeat(" ", maxLine) + valid,
		"control character":  strings.Replace(valid, `"state":"working"`, `"state":"working","message":"a\u001bb"`, 1),
		"path as identifier": strings.Replace(valid, `"state":"working"`, `"state":"working","agent_session_id":"/tmp/other"`, 1),
		"future seq":         strings.Replace(valid, `"state":"working"`, `"state":"working","seq":18446744073709551615`, 1),
	} {
		t.Run(name, func(t *testing.T) {
			client, server := net.Pipe()
			defer client.Close()
			_ = client.SetDeadline(time.Now().Add(time.Second))
			called := make(chan bool, 1)
			done := make(chan struct{})
			go func() {
				defer close(done)
				handle(server, "pane-1", func(request) bool { called <- true; return true })
			}()
			_, _ = io.WriteString(client, frame+"\n")
			reply, _ := readLine(client)
			<-done
			select {
			case <-called:
				t.Fatal("denied frame reached upstream")
			default:
			}
			if name != "oversize" && !strings.Contains(string(reply), "denied") {
				t.Fatalf("missing denial: %q", reply)
			}
		})
	}
}

func TestForwardUsesHerdrEnvelope(t *testing.T) {
	// macOS has a short sun_path limit; avoid long test runner temp paths.
	dir, err := os.MkdirTemp("/tmp", "sbh-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "mock.sock")
	ln, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		var req request
		if json.NewDecoder(bufio.NewReader(c)).Decode(&req) == nil {
			_ = json.NewEncoder(c).Encode(map[string]any{"id": req.ID, "result": map[string]string{"ignored": "upstream private details"}})
		}
	}()
	if !forward(path, request{ID: "one", Method: report}) {
		t.Fatal("valid Herdr acknowledgement rejected")
	}
}
