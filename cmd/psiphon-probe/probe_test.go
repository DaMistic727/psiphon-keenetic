package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync/atomic"
	"testing"
	"time"
)

// startLocalSOCKS5 starts a minimal RFC 1928 SOCKS5 CONNECT proxy on 127.0.0.1:0.
// It counts accepted connections so tests can prove traffic went strictly through SOCKS5.
func startLocalSOCKS5(t *testing.T) (string, *atomic.Int64, func()) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen socks5: %v", err)
	}
	var count atomic.Int64
	done := make(chan struct{})

	go func() {
		defer close(done)
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			count.Add(1)
			go handleSOCKS5Conn(c)
		}
	}()

	return ln.Addr().String(), &count, func() {
		_ = ln.Close()
		<-done
	}
}

func handleSOCKS5Conn(c net.Conn) {
	defer func() { _ = c.Close() }()
	_ = c.SetDeadline(time.Now().Add(10 * time.Second))

	hdr := make([]byte, 2)
	if _, err := io.ReadFull(c, hdr); err != nil || hdr[0] != 0x05 {
		return
	}
	methods := make([]byte, hdr[1])
	if _, err := io.ReadFull(c, methods); err != nil {
		return
	}
	if _, err := c.Write([]byte{0x05, 0x00}); err != nil {
		return
	}

	req := make([]byte, 4)
	if _, err := io.ReadFull(c, req); err != nil || req[0] != 0x05 || req[1] != 0x01 {
		return
	}

	var host string
	switch req[3] {
	case 0x01:
		ip := make([]byte, 4)
		if _, err := io.ReadFull(c, ip); err != nil {
			return
		}
		host = net.IP(ip).String()
	case 0x03:
		l := make([]byte, 1)
		if _, err := io.ReadFull(c, l); err != nil {
			return
		}
		dom := make([]byte, l[0])
		if _, err := io.ReadFull(c, dom); err != nil {
			return
		}
		host = string(dom)
	case 0x04:
		ip := make([]byte, 16)
		if _, err := io.ReadFull(c, ip); err != nil {
			return
		}
		host = net.IP(ip).String()
	default:
		return
	}

	portBuf := make([]byte, 2)
	if _, err := io.ReadFull(c, portBuf); err != nil {
		return
	}
	port := binary.BigEndian.Uint16(portBuf)
	target, err := net.DialTimeout("tcp", net.JoinHostPort(host, strconv.Itoa(int(port))), 5*time.Second)
	if err != nil {
		_, _ = c.Write([]byte{0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
		return
	}
	defer func() { _ = target.Close() }()

	if _, err := c.Write([]byte{0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0}); err != nil {
		return
	}
	_ = c.SetDeadline(time.Time{})

	errCh := make(chan error, 2)
	go func() {
		_, e := io.Copy(target, c)
		errCh <- e
	}()
	go func() {
		_, e := io.Copy(c, target)
		errCh <- e
	}()
	<-errCh
}

func startHTTP2TestServer(t *testing.T, handler http.Handler) (*httptest.Server, *x509.CertPool) {
	t.Helper()
	srv := httptest.NewUnstartedServer(handler)
	srv.EnableHTTP2 = true
	srv.StartTLS()
	t.Cleanup(srv.Close)

	pool := x509.NewCertPool()
	pool.AddCert(srv.Certificate())
	return srv, pool
}

func TestSOCKS5OnlyNoWANFallback(t *testing.T) {
	var directHits atomic.Int64
	srv, pool := startHTTP2TestServer(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		directHits.Add(1)
		w.WriteHeader(http.StatusNoContent)
	}))

	// Find a guaranteed closed local port (listen then immediately close).
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	closedAddr := ln.Addr().String()
	_ = ln.Close()

	client, err := NewProbeClient(closedAddr, "chrome", pool, false)
	if err != nil {
		t.Fatalf("NewProbeClient: %v", err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()

	res := runProbe(ctx, client, ProbeConfig{
		Mode: "diag",
		URL:  srv.URL,
	})
	if res.OK || res.ExitCode != ExitInconclusive || res.Detail != "socks5-connect-failed" {
		t.Fatalf("expected fail-closed socks5-connect-failed, got %+v", res)
	}
	if directHits.Load() != 0 {
		t.Fatalf("SECURITY FAILURE: direct WAN hit occurred (%d) when SOCKS5 was unreachable!", directHits.Load())
	}
}

func TestUTLSProfilesAndHTTP2Negotiation(t *testing.T) {
	socksAddr, socksCount, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	srv, pool := startHTTP2TestServer(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Proto", r.Proto)
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("hello-h2"))
	}))

	for _, prof := range []string{"chrome", "firefox", "random"} {
		t.Run(prof, func(t *testing.T) {
			before := socksCount.Load()
			client, err := NewProbeClient(socksAddr, prof, pool, false)
			if err != nil {
				t.Fatalf("NewProbeClient(%s): %v", prof, err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()

			res := runProbe(ctx, client, ProbeConfig{
				Mode: "diag",
				URL:  srv.URL,
			})
			if !res.OK || res.ExitCode != ExitOK {
				t.Fatalf("profile %s failed: %+v", prof, res)
			}
			if socksCount.Load() <= before {
				t.Fatalf("profile %s did not traverse SOCKS5 proxy", prof)
			}
			if res.HTTPCode != 200 || res.BytesRead != 8 {
				t.Fatalf("unexpected metrics for %s: %+v", prof, res)
			}
			if res.ALPN != "h2" {
				t.Fatalf("expected h2 ALPN for %s, got %q", prof, res.ALPN)
			}
			if res.BrowserEmulation != "tls-h2-only" {
				t.Fatalf("missing honest browser_emulation marker: %q", res.BrowserEmulation)
			}
		})
	}
}

func TestYouTubeGeminiAIStudioCustomProbes(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	mux := http.NewServeMux()
	mux.HandleFunc("/yt-de", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<html>"GL":"DE"</html>`))
	})
	mux.HandleFunc("/yt-ru", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<html>"GL":"RU"</html>`))
	})
	mux.HandleFunc("/gem-app", func(w http.ResponseWriter, r *http.Request) {
		http.SetCookie(w, &http.Cookie{Name: "NID", Value: "test"})
		_, _ = w.Write([]byte(`{"cfb2h":"boq_test","FdrFJe":"12345"}`))
	})
	mux.HandleFunc("/gem-ok", func(w http.ResponseWriter, r *http.Request) {
		if _, err := r.Cookie("NID"); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		_, _ = w.Write([]byte(`["wrb.fr",null,"SWML_DESCRIPTION Berlin"]`))
	})
	mux.HandleFunc("/gem-1060", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`["wrb.fr",null,"BardErrorInfo",[1060,null]]`))
	})
	mux.HandleFunc("/ai-ok", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<html>AI Studio Ready</html>`))
	})
	mux.HandleFunc("/ai-refused", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<html>Google AI Studio is not available in your country (available_regions)</html>`))
	})
	mux.HandleFunc("/ai-503", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusServiceUnavailable)
	})
	mux.HandleFunc("/custom", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"status":"healthy"}`))
	})
	mux.HandleFunc("/slow", func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-time.After(5 * time.Second):
		case <-r.Context().Done():
		}
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, true)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	// YouTube OK
	r := runProbe(ctx, client, ProbeConfig{Mode: "youtube", YouTubeURL: srv.URL + "/yt-de", DenyRegions: "RU BY", ServerRegion: "DE"})
	if !r.OK || r.GL != "DE" || formatKV(r) != "verdict=ok detail=gl-DE gl=DE" {
		t.Fatalf("youtube DE failed: %+v", r)
	}
	// YouTube denied
	r = runProbe(ctx, client, ProbeConfig{Mode: "youtube", YouTubeURL: srv.URL + "/yt-ru", DenyRegions: "RU BY"})
	if r.OK || r.ExitCode != ExitFailed || r.Verdict != "google-denied" {
		t.Fatalf("youtube RU deny failed: %+v", r)
	}
	// YouTube seek-gl-ru
	r = runProbe(ctx, client, ProbeConfig{Mode: "youtube", YouTubeURL: srv.URL + "/yt-ru", SeekGLRU: true})
	if !r.OK || r.ExitCode != ExitOK {
		t.Fatalf("youtube seek-gl-ru failed: %+v", r)
	}
	// Gemini OK (verifies cookie jar)
	r = runProbe(ctx, client, ProbeConfig{Mode: "gemini", GeminiAppURL: srv.URL + "/gem-app", GeminiAPIURL: srv.URL + "/gem-ok"})
	if !r.OK || r.Verdict != "ok" {
		t.Fatalf("gemini ok failed: %+v", r)
	}
	// Gemini 1060 refused
	r = runProbe(ctx, client, ProbeConfig{Mode: "gemini", GeminiAppURL: srv.URL + "/gem-app", GeminiAPIURL: srv.URL + "/gem-1060"})
	if r.OK || r.ExitCode != ExitFailed || r.Verdict != "gemini-refused" {
		t.Fatalf("gemini 1060 failed: %+v", r)
	}
	// AI Studio OK / refused / 503 inconclusive
	r = runProbe(ctx, client, ProbeConfig{Mode: "aistudio", AIStudioURL: srv.URL + "/ai-ok"})
	if !r.OK || r.ExitCode != ExitOK {
		t.Fatalf("aistudio ok failed: %+v", r)
	}
	r = runProbe(ctx, client, ProbeConfig{Mode: "aistudio", AIStudioURL: srv.URL + "/ai-refused"})
	if r.OK || r.ExitCode != ExitFailed || r.Verdict != "aistudio-refused" {
		t.Fatalf("aistudio refused failed: %+v", r)
	}
	r = runProbe(ctx, client, ProbeConfig{Mode: "aistudio", AIStudioURL: srv.URL + "/ai-503"})
	if r.OK || r.ExitCode != ExitInconclusive {
		t.Fatalf("aistudio 503 should be inconclusive: %+v", r)
	}
	// Custom URL validation & match/warn/fail
	r = runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: "http://example.com"})
	if r.ExitCode != ExitLocalError {
		t.Fatalf("custom http:// must fail with local-error: %+v", r)
	}
	r = runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/custom", ExpectCode: 200, ExpectSubstr: "healthy"})
	if !r.OK || r.ExitCode != ExitOK {
		t.Fatalf("custom match failed: %+v", r)
	}
	r = runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/custom", ExpectCode: 200, ExpectSubstr: "missing", Rotate: false})
	if !r.OK || r.Verdict != "custom-warn" {
		t.Fatalf("custom warn failed: %+v", r)
	}
	r = runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/custom", ExpectCode: 200, ExpectSubstr: "missing", Rotate: true})
	if r.OK || r.ExitCode != ExitFailed || r.Verdict != "custom-failed" {
		t.Fatalf("custom fail failed: %+v", r)
	}
	// Strict timeout enforcement
	tctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	start := time.Now()
	r = runProbe(tctx, client, ProbeConfig{Mode: "diag", URL: srv.URL + "/slow"})
	if r.OK || r.ExitCode != ExitInconclusive || time.Since(start) > 2*time.Second {
		t.Fatalf("timeout enforcement failed (%v): %+v", time.Since(start), r)
	}
	// JSON serialization check
	raw, err := json.Marshal(r)
	if err != nil || len(raw) == 0 {
		t.Fatalf("json marshal failed: %v", err)
	}
}

func TestValidateSocksAddrAndProfiles(t *testing.T) {
	if err := ValidateSocksAddr(""); err == nil {
		t.Fatal("expected error for empty socks addr")
	}
	if err := ValidateSocksAddr("socks5://127.0.0.1:10810"); err == nil {
		t.Fatal("expected error for URL scheme in socks addr")
	}
	if err := ValidateSocksAddr("127.0.0.1:70000"); err == nil {
		t.Fatal("expected error for out-of-range port")
	}
	if err := ValidateSocksAddr("127.0.0.1:10810"); err != nil {
		t.Fatalf("unexpected error for valid addr: %v", err)
	}
	if _, err := NewProbeClient("127.0.0.1:10810", "invalid-browser", nil, false); err == nil {
		t.Fatal("expected error for invalid profile")
	}
}

func TestRandomProfileRepeatedHandshakes(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	// 1. Repeated handshakes against TLS 1.3 + HTTP/2 server (Go stdlib prefers
	// X25519MLKEM768; previously ~14% failed with HRR alertInternalError).
	h2Srv, h2Pool := startHTTP2TestServer(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	clientH2, err := NewProbeClient(socksAddr, "random", h2Pool, false)
	if err != nil {
		t.Fatalf("NewProbeClient(h2): %v", err)
	}
	for i := 0; i < 50; i++ {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		res := runProbe(ctx, clientH2, ProbeConfig{Mode: "diag", URL: h2Srv.URL})
		cancel()
		if !res.OK || res.ExitCode != ExitOK {
			t.Fatalf("TLS1.3+H2 random handshake iteration %d failed: %+v", i, res)
		}
		if res.ALPN != "h2" {
			t.Fatalf("TLS1.3+H2 random handshake iteration %d: expected ALPN h2, got %q", i, res.ALPN)
		}
	}

	// 2. Repeated handshakes against TLS 1.3-only HTTP/2 server.
	h2Only13 := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	h2Only13.EnableHTTP2 = true
	h2Only13.TLS = &tls.Config{
		MinVersion: tls.VersionTLS13,
	}
	h2Only13.StartTLS()
	defer h2Only13.Close()
	h2Only13Pool := x509.NewCertPool()
	h2Only13Pool.AddCert(h2Only13.Certificate())

	client13, err := NewProbeClient(socksAddr, "random", h2Only13Pool, false)
	if err != nil {
		t.Fatalf("NewProbeClient(tls13-only): %v", err)
	}
	for i := 0; i < 20; i++ {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		res := runProbe(ctx, client13, ProbeConfig{Mode: "diag", URL: h2Only13.URL})
		cancel()
		if !res.OK || res.ExitCode != ExitOK || res.ALPN != "h2" {
			t.Fatalf("TLS1.3-only random handshake iteration %d failed: %+v", i, res)
		}
	}

	// 3. Repeated handshakes against TLS 1.2-only HTTP/1.1 server.
	h1Srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	h1Srv.TLS = &tls.Config{
		MinVersion: tls.VersionTLS12,
		MaxVersion: tls.VersionTLS12,
	}
	h1Srv.StartTLS()
	defer h1Srv.Close()
	h1Pool := x509.NewCertPool()
	h1Pool.AddCert(h1Srv.Certificate())

	clientH1, err := NewProbeClient(socksAddr, "random", h1Pool, false)
	if err != nil {
		t.Fatalf("NewProbeClient(h1): %v", err)
	}
	for i := 0; i < 20; i++ {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		res := runProbe(ctx, clientH1, ProbeConfig{Mode: "diag", URL: h1Srv.URL})
		cancel()
		if !res.OK || res.ExitCode != ExitOK {
			t.Fatalf("TLS1.2+H1 random handshake iteration %d failed: %+v", i, res)
		}
		if res.ALPN != "http/1.1" {
			t.Fatalf("TLS1.2+H1 random handshake iteration %d: expected ALPN http/1.1, got %q", i, res.ALPN)
		}
	}
}
