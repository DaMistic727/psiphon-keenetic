package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"
)

var version = "dev"

func formatKV(res ProbeResult) string {
	out := fmt.Sprintf("verdict=%s detail=%s", res.Verdict, res.Detail)
	if res.GL != "" {
		out += " gl=" + res.GL
	}
	if res.Stage != "" {
		out += " stage=" + res.Stage
	}
	if res.Reason != "" {
		out += " reason=" + res.Reason
	}
	if res.DeadlineMs > 0 {
		out += fmt.Sprintf(" deadline_ms=%d", res.DeadlineMs)
	}
	if res.DurationMs > 0 {
		out += fmt.Sprintf(" duration_ms=%d", res.DurationMs)
	}
	return out
}

func socks5CheckResultToProbeResult(r SOCKS5CheckResult) ProbeResult {
	verdict := "failed"
	if r.OK {
		verdict = "ok"
	} else if r.ExitCode == ExitInconclusive || r.ExitCode == ExitLocalError {
		verdict = "inconclusive"
	}
	if r.ExitCode == ExitLocalError {
		verdict = "local-error"
	}
	return ProbeResult{
		OK:               r.OK,
		Mode:             "socks5",
		Verdict:          verdict,
		Detail:           sanitizeDetail(r.Detail),
		ExitCode:         r.ExitCode,
		BrowserEmulation: "none",
		Note:             "LOCAL RFC 1928 method negotiation only; no CONNECT and no WAN required",
		Stage:            r.Stage,
		Reason:           r.Reason,
		DeadlineMs:       r.DeadlineMs,
		DurationMs:       r.DurationMs,
	}
}

func main() {
	var (
		showVersion  bool
		mode         string
		socksAddr    string
		profile      string
		timeoutSec   int
		denyRegions  string
		serverRegion string
		seekGLRU     bool
		stalledCheck bool
		customURL    string
		expectCode   int
		expectSubstr string
		rotate       bool
		caFile       string
		kvMode       bool
		jsonMode     bool
	)

	flag.BoolVar(&showVersion, "version", false, "Print psiphon-probe version and exit")
	flag.StringVar(&mode, "mode", "diag", "Probe mode: youtube|gemini|aistudio|custom|diag")
	flag.StringVar(&socksAddr, "socks", "127.0.0.1:10810", "SOCKS5 proxy address (host:port); strict SOCKS5-only, never falls back to WAN")
	flag.StringVar(&profile, "profile", "chrome", "uTLS ClientHello profile: chrome|firefox|random")
	flag.IntVar(&timeoutSec, "timeout", 20, "Overall timeout in seconds (1..60)")
	flag.StringVar(&denyRegions, "deny", "RU BY IR SY CU KP CN VE", "Space-separated denied ISO-3166 country codes")
	flag.StringVar(&serverRegion, "server-region", "", "Expected Psiphon server region (optional)")
	flag.BoolVar(&seekGLRU, "seek-gl-ru", false, "YouTube mode: require GL=RU instead of rejecting RU")
	flag.BoolVar(&stalledCheck, "stalled-check", false, "YouTube mode: verify stalled tunnel via Cloudflare generate_204 on drop")
	flag.StringVar(&customURL, "url", "", "Target https:// URL (for custom or diag mode)")
	flag.IntVar(&expectCode, "expect-code", 200, "Expected HTTP status code (custom mode)")
	flag.StringVar(&expectSubstr, "expect-substr", "", "Expected fixed substring in body (custom mode)")
	flag.BoolVar(&rotate, "rotate", false, "Custom mode: exit 1 on mismatch instead of 0 (warn)")
	flag.StringVar(&caFile, "ca-cert", "", "Optional PEM CA bundle path")
	flag.BoolVar(&kvMode, "kv", false, "Output key=value line compatible with psiphon-check-* modules")
	flag.BoolVar(&jsonMode, "json", false, "Output structured single-line JSON (default)")
	flag.Parse()

	if showVersion {
		fmt.Printf("psiphon-probe %s (uTLS+HTTP/2, SOCKS5-only, tls-h2-only, ops=socks5-check-v1)\n", version)
		os.Exit(0)
	}

	if timeoutSec < 1 || timeoutSec > 60 {
		emitAndExit(ProbeResult{
			Mode:             mode,
			Verdict:          "local-error",
			Detail:           "timeout-out-of-range",
			ExitCode:         ExitLocalError,
			BrowserEmulation: "tls-h2-only",
		}, kvMode)
	}

	if mode == "socks5" || mode == "socks5-check" {
		// CheckSOCKS5 owns the strict absolute connect/write/read deadline.
		// The outer context is a safety net one second later.
		ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeoutSec+1)*time.Second)
		res := CheckSOCKS5(ctx, socksAddr, time.Duration(timeoutSec)*time.Second)
		cancel()
		emitAndExit(socks5CheckResultToProbeResult(res), kvMode)
	}

	rootCAs, err := LoadRootCAs(caFile)
	if err != nil {
		emitAndExit(ProbeResult{
			Mode:             mode,
			Verdict:          "local-error",
			Detail:           sanitizeDetail(err.Error()),
			ExitCode:         ExitLocalError,
			BrowserEmulation: "tls-h2-only",
		}, kvMode)
	}

	useCookies := mode == "gemini"
	client, err := NewProbeClient(socksAddr, profile, rootCAs, useCookies)
	if err != nil {
		emitAndExit(ProbeResult{
			Mode:             mode,
			Verdict:          "local-error",
			Detail:           sanitizeDetail(err.Error()),
			ExitCode:         ExitLocalError,
			BrowserEmulation: "tls-h2-only",
		}, kvMode)
	}
	client.DialTimeout = time.Duration(timeoutSec) * time.Second
	if client.DialTimeout > 10*time.Second {
		client.DialTimeout = 10 * time.Second
	}

	sigCtx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	ctx, cancel := context.WithTimeout(sigCtx, time.Duration(timeoutSec)*time.Second)
	defer cancel()

	cfg := ProbeConfig{
		Mode:         mode,
		SocksAddr:    socksAddr,
		Profile:      profile,
		DenyRegions:  denyRegions,
		ServerRegion: serverRegion,
		SeekGLRU:     seekGLRU,
		StalledCheck: stalledCheck,
		URL:          customURL,
		ExpectCode:   expectCode,
		ExpectSubstr: expectSubstr,
		Rotate:       rotate,
	}

	_ = jsonMode // default unless --kv
	res := runProbe(ctx, client, cfg)
	emitAndExit(res, kvMode)
}

func emitAndExit(res ProbeResult, kvMode bool) {
	if kvMode {
		fmt.Println(formatKV(res))
	} else {
		enc := json.NewEncoder(os.Stdout)
		enc.SetEscapeHTML(false)
		_ = enc.Encode(res)
	}
	os.Exit(res.ExitCode)
}
