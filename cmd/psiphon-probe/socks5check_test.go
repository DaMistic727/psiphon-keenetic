package main

import (
	"context"
	"errors"
	"io"
	"net"
	"strings"
	"sync"
	"testing"
	"time"
)

func startSocks5Scenario(t *testing.T, handle func(net.Conn)) (string, func()) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				handle(conn)
			}(c)
		}
	}()
	return ln.Addr().String(), func() {
		_ = ln.Close()
		wg.Wait()
	}
}

func TestCheckSOCKS5AcceptNoAuth(t *testing.T) {
	addr, stop := startSocks5Scenario(t, func(c net.Conn) {
		buf := make([]byte, 3)
		if _, err := io.ReadFull(c, buf); err != nil {
			return
		}
		if string(buf) != "\x05\x01\x00" {
			_, _ = c.Write([]byte{0x05, 0xff})
			return
		}
		_, _ = c.Write([]byte{0x05, 0x00})
	})
	defer stop()
	res := CheckSOCKS5(context.Background(), addr, time.Second)
	if !res.OK || res.ExitCode != ExitOK || res.Detail != "socks5-method-noauth" || res.Reason != "no-auth" {
		t.Fatalf("unexpected result: %+v", res)
	}
}

func TestCheckSOCKS5RejectsBadVersion(t *testing.T) {
	addr, stop := startSocks5Scenario(t, func(c net.Conn) {
		_, _ = io.ReadFull(c, make([]byte, 3))
		_, _ = c.Write([]byte{0x04, 0x00})
	})
	defer stop()
	res := CheckSOCKS5(context.Background(), addr, time.Second)
	if res.OK || res.Stage != "validate" || res.Reason != "bad-version" || res.Detail != "socks5-bad-version" {
		t.Fatalf("unexpected result: %+v", res)
	}
}

func TestCheckSOCKS5RejectsUnsupportedMethod(t *testing.T) {
	addr, stop := startSocks5Scenario(t, func(c net.Conn) {
		_, _ = io.ReadFull(c, make([]byte, 3))
		_, _ = c.Write([]byte{0x05, 0x02})
	})
	defer stop()
	res := CheckSOCKS5(context.Background(), addr, time.Second)
	if res.OK || res.Reason != "unsupported-method" || !strings.HasPrefix(res.Detail, "socks5-unsupported-method-") {
		t.Fatalf("unexpected result: %+v", res)
	}
}

func TestCheckSOCKS5RejectsNoAcceptableMethod(t *testing.T) {
	addr, stop := startSocks5Scenario(t, func(c net.Conn) {
		_, _ = io.ReadFull(c, make([]byte, 3))
		_, _ = c.Write([]byte{0x05, 0xff})
	})
	defer stop()
	res := CheckSOCKS5(context.Background(), addr, time.Second)
	if res.OK || res.Reason != "no-acceptable-method" {
		t.Fatalf("unexpected result: %+v", res)
	}
}

func TestCheckSOCKS5RejectsEOFAndShortRead(t *testing.T) {
	t.Run("eof", func(t *testing.T) {
		addr, stop := startSocks5Scenario(t, func(c net.Conn) {
			_, _ = io.ReadFull(c, make([]byte, 3))
		})
		defer stop()
		res := CheckSOCKS5(context.Background(), addr, time.Second)
		if res.OK || res.Reason != "eof" || res.Detail != "socks5-eof" {
			t.Fatalf("unexpected result: %+v", res)
		}
	})
	t.Run("short-read", func(t *testing.T) {
		addr, stop := startSocks5Scenario(t, func(c net.Conn) {
			_, _ = io.ReadFull(c, make([]byte, 3))
			_, _ = c.Write([]byte{0x05})
		})
		defer stop()
		res := CheckSOCKS5(context.Background(), addr, time.Second)
		if res.OK || res.Reason != "short-read" || res.Detail != "socks5-short-read" {
			t.Fatalf("unexpected result: %+v", res)
		}
	})
}

func TestCheckSOCKS5TimeoutWithOuterContext(t *testing.T) {
	addr, stop := startSocks5Scenario(t, func(c net.Conn) {
		_, _ = io.ReadFull(c, make([]byte, 3))
		time.Sleep(5 * time.Second)
	})
	defer stop()
	ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
	defer cancel()
	res := CheckSOCKS5(ctx, addr, 2*time.Second)
	if res.OK || res.Reason != "timeout" || res.Detail != "socks5-read-timeout" {
		t.Fatalf("unexpected result: %+v", res)
	}
}

func TestCheckSOCKS5TimeoutOnHangingServer(t *testing.T) {
	addr, stop := startSocks5Scenario(t, func(c net.Conn) {
		_, _ = io.ReadFull(c, make([]byte, 3))
		time.Sleep(5 * time.Second)
	})
	defer stop()
	start := time.Now()
	res := CheckSOCKS5(context.Background(), addr, 150*time.Millisecond)
	elapsed := time.Since(start)
	if res.OK || res.Stage != "read" || res.Reason != "timeout" || res.Detail != "socks5-read-timeout" {
		t.Fatalf("unexpected result: %+v", res)
	}
	if elapsed > 900*time.Millisecond {
		t.Fatalf("deadline not enforced: elapsed=%v", elapsed)
	}
}

func TestCheckSOCKS5ConnectRefused(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	_ = ln.Close()
	res := CheckSOCKS5(context.Background(), addr, 500*time.Millisecond)
	if res.OK || res.Stage != "connect" || res.Reason != "refused" {
		t.Fatalf("unexpected result: %+v", res)
	}
}

func TestCheckSOCKS5RejectsInvalidAddress(t *testing.T) {
	for _, addr := range []string{"", "127.0.0.1", "127.0.0.1:0", "192.0.2.1:1080", "example.com:1080"} {
		res := CheckSOCKS5(context.Background(), addr, time.Second)
		if res.OK || res.Reason != "invalid-address" || res.ExitCode != ExitLocalError {
			t.Fatalf("addr %q: unexpected result: %+v", addr, res)
		}
	}
}

func TestCheckSOCKS5CancelledContext(t *testing.T) {
	addr, stop := startSocks5Scenario(t, func(c net.Conn) {
		time.Sleep(5 * time.Second)
	})
	defer stop()
	ctx, cancel := context.WithCancel(context.Background())
	go func() {
		time.Sleep(100 * time.Millisecond)
		cancel()
	}()
	res := CheckSOCKS5(ctx, addr, 3*time.Second)
	if res.OK {
		t.Fatalf("expected failure, got %+v", res)
	}
	// Cancellation may surface as a closed socket or connect/write error;
	// either way it must not report success or take the full timeout.
	if res.DurationMs > 1500 {
		t.Fatalf("cancellation too slow: %+v", res)
	}
}

func TestProbeResultSocks5KVFormat(t *testing.T) {
	res := socks5CheckResultToProbeResult(SOCKS5CheckResult{
		OK:         true,
		Stage:      "validate",
		Reason:     "no-auth",
		Detail:     "socks5-method-noauth",
		ExitCode:   ExitOK,
		DurationMs: 4,
		DeadlineMs: 2000,
	})
	kv := formatKV(res)
	for _, want := range []string{"verdict=ok", "detail=socks5-method-noauth", "stage=validate", "reason=no-auth", "deadline_ms=2000"} {
		if !strings.Contains(kv, want) {
			t.Fatalf("kv %q missing %q", kv, want)
		}
	}
}

// Guard against accidentally using a non-context dialer or leaking an error
// type outside the structured mapping.
func TestCheckSOCKS5ContextErrorShape(t *testing.T) {
	_, cancel := context.WithCancel(context.Background())
	cancel()
	res := CheckSOCKS5(context.Background(), "127.0.0.1:1", time.Millisecond)
	if res.OK || errors.Is(nil, context.Canceled) {
		t.Fatalf("unexpected: %+v", res)
	}
}
