package main

import (
	"context"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestAuditA45BodyLimitBoundaries(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	const limit = 256 * 1024
	const marker = "ENDMARKER"

	mux := http.NewServeMux()
	mux.HandleFunc("/under", func(w http.ResponseWriter, r *http.Request) {
		body := strings.Repeat("a", limit-1-len(marker)) + marker
		_, _ = w.Write([]byte(body))
	})
	mux.HandleFunc("/exact", func(w http.ResponseWriter, r *http.Request) {
		body := strings.Repeat("a", limit-len(marker)) + marker
		_, _ = w.Write([]byte(body))
	})
	mux.HandleFunc("/over", func(w http.ResponseWriter, r *http.Request) {
		body := strings.Repeat("a", limit+1-len(marker)) + marker
		_, _ = w.Write([]byte(body))
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, false)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	r := runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/under", ExpectCode: 200, ExpectSubstr: marker, Rotate: true})
	if !r.OK || r.ExitCode != ExitOK {
		t.Fatalf("A-45 limit-1 expected ok, got %+v", r)
	}

	r = runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/exact", ExpectCode: 200, ExpectSubstr: marker, Rotate: true})
	if !r.OK || r.ExitCode != ExitOK {
		t.Fatalf("A-45 exact limit expected ok, got %+v", r)
	}

	r = runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/over", ExpectCode: 200, ExpectSubstr: marker, Rotate: true})
	if r.OK || r.ExitCode != ExitInconclusive || r.Verdict != "inconclusive" || r.Detail != "body-too-large" {
		t.Fatalf("A-45 limit+1 must fail closed as inconclusive/body-too-large (not custom-failed or ok), got %+v", r)
	}
}

func TestAuditA46RedirectLimitAndInvalidLocation(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	mux := http.NewServeMux()
	mux.HandleFunc("/hop1", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/hop2", http.StatusFound)
	})
	mux.HandleFunc("/hop2", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/hop3", http.StatusFound)
	})
	mux.HandleFunc("/hop3", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/hop4", http.StatusFound)
	})
	mux.HandleFunc("/hop4", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("/downgrade", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "http://example.invalid/plain", http.StatusFound)
	})
	mux.HandleFunc("/empty-loc", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusFound)
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, false)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	// diag allows maxRedirects=2; 3 hops must error with too-many-redirects, NOT ok(302)
	r := runProbe(ctx, client, ProbeConfig{Mode: "diag", URL: srv.URL + "/hop1"})
	if r.OK || r.ExitCode != ExitInconclusive || r.Detail != "too-many-redirects" {
		t.Fatalf("A-46 exceeding maxRedirects must return inconclusive/too-many-redirects, got %+v", r)
	}

	// Non-HTTPS redirect Location must return invalid-redirect (not read closed body)
	r = runProbe(ctx, client, ProbeConfig{Mode: "diag", URL: srv.URL + "/downgrade"})
	if r.OK || r.ExitCode != ExitInconclusive || r.Detail != "invalid-redirect" {
		t.Fatalf("A-46 http:// redirect must return inconclusive/invalid-redirect, got %+v", r)
	}

	// Missing Location header on 302 when redirects are enabled must return invalid-redirect
	r = runProbe(ctx, client, ProbeConfig{Mode: "diag", URL: srv.URL + "/empty-loc"})
	if r.OK || r.ExitCode != ExitInconclusive || r.Detail != "invalid-redirect" {
		t.Fatalf("A-46 empty Location redirect must return inconclusive/invalid-redirect, got %+v", r)
	}
}

func TestAuditA47CustomDoesNotFollowRedirects(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	mux := http.NewServeMux()
	mux.HandleFunc("/redir", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/final", http.StatusFound)
	})
	mux.HandleFunc("/final", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("final-page"))
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, false)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	// Expecting 302 against 302->200 must succeed without following redirect
	r := runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/redir", ExpectCode: 302, Rotate: true})
	if !r.OK || r.ExitCode != ExitOK || r.HTTPCode != 302 {
		t.Fatalf("A-47 custom expect 302 must match initial 302, got %+v", r)
	}

	// Expecting 200 against 302->200 must fail (matches curl psiphon-check-custom without -L)
	r = runProbe(ctx, client, ProbeConfig{Mode: "custom", URL: srv.URL + "/redir", ExpectCode: 200, Rotate: true})
	if r.OK || r.ExitCode != ExitFailed || r.Verdict != "custom-failed" || r.HTTPCode != 302 {
		t.Fatalf("A-47 custom expect 200 on 302 must fail without following redirect, got %+v", r)
	}
}

func TestAuditA71CookieJarPublicSuffixList(t *testing.T) {
	cNoJar, err := NewProbeClient("127.0.0.1:10810", "chrome", nil, false)
	if err != nil {
		t.Fatal(err)
	}
	if cNoJar.Jar != nil {
		t.Fatal("A-71: useCookies=false must keep Jar nil")
	}

	cJar, err := NewProbeClient("127.0.0.1:10810", "chrome", nil, true)
	if err != nil {
		t.Fatal(err)
	}
	if cJar.Jar == nil {
		t.Fatal("A-71: useCookies=true must create Jar")
	}

	uA, _ := url.Parse("https://a.example.co.uk/")
	uB, _ := url.Parse("https://b.example.co.uk/")

	cJar.Jar.SetCookies(uA, []*http.Cookie{
		{Name: "super", Value: "bad", Domain: "co.uk", Path: "/"},
		{Name: "hostonly", Value: "ok", Path: "/"},
	})

	for _, ck := range cJar.Jar.Cookies(uB) {
		if ck.Name == "super" || ck.Name == "hostonly" {
			t.Fatalf("A-71: leaked cookie %q to b.example.co.uk (missing PublicSuffixList)", ck.Name)
		}
	}
	foundHostOnly := false
	for _, ck := range cJar.Jar.Cookies(uA) {
		if ck.Name == "hostonly" {
			foundHostOnly = true
		}
	}
	if !foundHostOnly {
		t.Fatal("A-71: expected hostonly cookie to remain available for a.example.co.uk")
	}
}

func TestAuditA58AIStudioParity(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	mux := http.NewServeMux()
	mux.HandleFunc("/404", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNotFound)
		_, _ = w.Write([]byte("not found"))
	})
	mux.HandleFunc("/403", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusForbidden)
		_, _ = w.Write([]byte("forbidden"))
	})
	mux.HandleFunc("/hyphen", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("see available-regions page"))
	})
	mux.HandleFunc("/unsupported", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("Error: Region Not Supported"))
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, false)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	for _, path := range []string{"/404", "/403"} {
		r := runProbe(ctx, client, ProbeConfig{Mode: "aistudio", AIStudioURL: srv.URL + path})
		if r.OK || r.ExitCode != ExitInconclusive {
			t.Fatalf("A-58 %s must be inconclusive, got %+v", path, r)
		}
	}
	for _, path := range []string{"/hyphen", "/unsupported"} {
		r := runProbe(ctx, client, ProbeConfig{Mode: "aistudio", AIStudioURL: srv.URL + path})
		if r.OK || r.ExitCode != ExitFailed || r.Verdict != "aistudio-refused" {
			t.Fatalf("A-58 %s must be aistudio-refused, got %+v", path, r)
		}
	}
}

func TestAuditA59GeminiParity(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	mux := http.NewServeMux()
	mux.HandleFunc("/app", func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"cfb2h":"boq_test","FdrFJe":"12345"}`))
	})
	mux.HandleFunc("/empty-200", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("/benign-1060", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`["wrb.fr",null,"SWML_DESCRIPTION port=1060"]`))
	})
	mux.HandleFunc("/real-1060", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`["wrb.fr",null,"BardErrorInfo", [1060, null]]`))
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, true)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	r := runProbe(ctx, client, ProbeConfig{Mode: "gemini", GeminiAppURL: srv.URL + "/app", GeminiAPIURL: srv.URL + "/empty-200"})
	if r.OK || r.ExitCode != ExitInconclusive {
		t.Fatalf("A-59 empty HTTP 200 must be inconclusive, got %+v", r)
	}

	r = runProbe(ctx, client, ProbeConfig{Mode: "gemini", GeminiAppURL: srv.URL + "/app", GeminiAPIURL: srv.URL + "/benign-1060"})
	if !r.OK || r.ExitCode != ExitOK {
		t.Fatalf("A-59 benign 1060 with SWML_DESCRIPTION must be ok, got %+v", r)
	}

	r = runProbe(ctx, client, ProbeConfig{Mode: "gemini", GeminiAppURL: srv.URL + "/app", GeminiAPIURL: srv.URL + "/real-1060"})
	if r.OK || r.ExitCode != ExitFailed || r.Verdict != "gemini-refused" {
		t.Fatalf("A-59 BardErrorInfo,[1060] must be gemini-refused, got %+v", r)
	}
}

func TestAuditA44YouTubeStalledTunnelDetection(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	mux := http.NewServeMux()
	mux.HandleFunc("/cf-204", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, false)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	// With StalledCheck=true and a live backup 204 endpoint, a broken YouTube
	// endpoint (closed port) must classify as stalled-tunnel (exit 5).
	deadSrv, _ := startHTTP2TestServer(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	deadURL := deadSrv.URL
	deadSrv.Close()

	r := runProbe(ctx, client, ProbeConfig{
		Mode:             "youtube",
		YouTubeURL:       deadURL,
		StalledCheck:     true,
		StalledBackupURL: srv.URL + "/cf-204",
	})
	if r.OK || r.Verdict != "stalled-tunnel" || r.ExitCode != ExitLocalError {
		t.Fatalf("A-44 stalled tunnel detection expected stalled-tunnel/5, got %+v", r)
	}

	// Oversize HTTP 200 YouTube response with StalledCheck=true must return
	// inconclusive (NOT stalled-tunnel).
	mux.HandleFunc("/yt-huge", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(strings.Repeat("x", 2*1024*1024+16)))
	})
	r = runProbe(ctx, client, ProbeConfig{
		Mode:             "youtube",
		YouTubeURL:       srv.URL + "/yt-huge",
		StalledCheck:     true,
		StalledBackupURL: srv.URL + "/cf-204",
	})
	if r.OK || r.Verdict != "inconclusive" || r.ExitCode != ExitInconclusive {
		t.Fatalf("oversize YouTube with StalledCheck must be inconclusive/2, got %+v", r)
	}
}

func TestAuditGeminiAppLargeBody2MiB(t *testing.T) {
	socksAddr, _, stopSocks := startLocalSOCKS5(t)
	defer stopSocks()

	mux := http.NewServeMux()
	mux.HandleFunc("/app-large", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		// > 512 KiB uncompressed HTML (matching real gemini.google.com/app)
		_, _ = w.Write([]byte(`"cfb2h":"boq_1","FdrFJe":"99"` + strings.Repeat(" ", 600*1024)))
	})
	mux.HandleFunc("/stream", func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`[["wrb.fr",null,"SWML_DESCRIPTION ok"]]`))
	})

	srv, pool := startHTTP2TestServer(t, mux)
	client, err := NewProbeClient(socksAddr, "chrome", pool, false)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	r := runProbe(ctx, client, ProbeConfig{
		Mode:         "gemini",
		GeminiAppURL: srv.URL + "/app-large",
		GeminiAPIURL: srv.URL + "/stream",
	})
	if !r.OK || r.ExitCode != ExitOK {
		t.Fatalf("probeGemini must accept 600 KiB /app HTML (2 MiB cap), got %+v", r)
	}
}
