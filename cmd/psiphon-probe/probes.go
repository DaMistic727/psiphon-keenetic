package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

const (
	ExitOK           = 0
	ExitFailed       = 1
	ExitInconclusive = 2
	ExitMismatch     = 3
	ExitCaptcha      = 4
	ExitLocalError   = 5
)

// ProbeResult is the structured outcome emitted in --json or --kv format.
type ProbeResult struct {
	OK               bool   `json:"ok"`
	Mode             string `json:"mode"`
	Verdict          string `json:"verdict"`
	Detail           string `json:"detail"`
	GL               string `json:"gl,omitempty"`
	HTTPCode         int    `json:"http_code"`
	ALPN             string `json:"alpn"`
	TLSProfile       string `json:"tls_profile"`
	TLSMs            int64  `json:"tls_ms"`
	TTFBMs           int64  `json:"ttfb_ms"`
	TotalMs          int64  `json:"total_ms"`
	BytesRead        int64  `json:"bytes"`
	ExitCode         int    `json:"exit_code"`
	BrowserEmulation string `json:"browser_emulation"`
	Note             string `json:"note"`
	Stage            string `json:"stage,omitempty"`
	Reason           string `json:"reason,omitempty"`
	DeadlineMs       int64  `json:"deadline_ms,omitempty"`
	DurationMs       int64  `json:"duration_ms,omitempty"`
}

// ProbeConfig controls probe behavior and endpoints (overridable in unit tests).
type ProbeConfig struct {
	Mode             string
	SocksAddr        string
	Profile          string
	DenyRegions      string
	ServerRegion     string
	SeekGLRU         bool
	StalledCheck     bool
	StalledBackupURL string
	URL              string
	ExpectCode       int
	ExpectSubstr     string
	Rotate           bool
	YouTubeURL       string
	GeminiAppURL     string
	GeminiAPIURL     string
	AIStudioURL      string
	DiagURL          string
}

var (
	reYouTubeGL       = regexp.MustCompile(`"GL"\s*:\s*"([A-Za-z]{2})"`)
	reGeminiBL        = regexp.MustCompile(`"cfb2h"\s*:\s*"([^"]+)"`)
	reGeminiSID       = regexp.MustCompile(`"FdrFJe"\s*:\s*"([^"]+)"`)
	reGeminiError1060 = regexp.MustCompile(`BardErrorInfo"\s*,\s*\[\s*1060([,\]]|$)`)
)

func newBaseResult(mode, profile string) ProbeResult {
	return ProbeResult{
		Mode:             mode,
		TLSProfile:       profile,
		BrowserEmulation: "tls-h2-only",
		Note:             "TLS ClientHello + HTTP/2 framing only; does not execute JS/DOM or full browser attestation",
	}
}

func applyMetrics(res *ProbeResult, m ProbeMetrics) {
	if m.TLSProfile != "" {
		res.TLSProfile = m.TLSProfile
	}
	res.ALPN = m.ALPN
	res.TLSMs = m.TLSMs
	res.TTFBMs = m.TTFBMs
	res.TotalMs = m.TotalMs
	res.HTTPCode = m.HTTPCode
	res.BytesRead = m.BytesRead
}

func regionInList(code, list string) bool {
	code = strings.ToUpper(strings.TrimSpace(code))
	if len(code) != 2 {
		return false
	}
	for _, tok := range strings.Fields(strings.ToUpper(strings.ReplaceAll(list, ",", " "))) {
		if tok == code {
			return true
		}
	}
	return false
}

// ValidateCustomURL enforces strict https:// URL safety (max 256 chars, no whitespace/controls).
func ValidateCustomURL(raw string) error {
	if raw == "" || len(raw) > 256 {
		return errors.New("custom URL must be non-empty and <= 256 bytes")
	}
	for i := 0; i < len(raw); i++ {
		b := raw[i]
		if b <= 0x20 || b == 0x7f || b == ';' || b == '"' || b == '\'' || b == '\\' {
			return errors.New("custom URL contains forbidden characters")
		}
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Host == "" {
		return errors.New("custom URL must be a valid https:// URL")
	}
	return nil
}

func classifyTransportErr(err error) (string, string, int) {
	msg := err.Error()
	if strings.Contains(msg, "invalid socks5") || strings.Contains(msg, "unsupported tls profile") || strings.Contains(msg, "read ca bundle") {
		return "local-error", sanitizeDetail(msg), ExitLocalError
	}
	if strings.Contains(msg, "socks5-connect-failed") {
		return "inconclusive", "socks5-connect-failed", ExitInconclusive
	}
	if strings.Contains(msg, "tls-handshake-failed") {
		return "inconclusive", "tls-handshake-failed", ExitInconclusive
	}
	if errors.Is(err, context.DeadlineExceeded) || strings.Contains(msg, "deadline exceeded") {
		return "inconclusive", "timeout", ExitInconclusive
	}
	return "inconclusive", sanitizeDetail(msg), ExitInconclusive
}

func sanitizeDetail(s string) string {
	s = strings.TrimSpace(s)
	var b strings.Builder
	for i := 0; i < len(s) && b.Len() < 80; i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == ':' {
			b.WriteByte(c)
		} else {
			b.WriteByte('-')
		}
	}
	out := strings.Trim(b.String(), "-")
	if out == "" {
		return "error"
	}
	return out
}

func runProbe(ctx context.Context, client *ProbeClient, cfg ProbeConfig) ProbeResult {
	switch cfg.Mode {
	case "youtube":
		return probeYouTube(ctx, client, cfg)
	case "gemini":
		return probeGemini(ctx, client, cfg)
	case "aistudio":
		return probeAIStudio(ctx, client, cfg)
	case "custom":
		return probeCustom(ctx, client, cfg)
	case "diag":
		return probeDiag(ctx, client, cfg)
	default:
		res := newBaseResult(cfg.Mode, client.Profile)
		res.Verdict = "local-error"
		res.Detail = "unknown-mode"
		res.ExitCode = ExitLocalError
		return res
	}
}

func probeYouTube(ctx context.Context, client *ProbeClient, cfg ProbeConfig) ProbeResult {
	res := newBaseResult("youtube", client.Profile)
	target := cfg.YouTubeURL
	if target == "" {
		target = "https://www.youtube.com/"
	}
	attemptBudget := func(parent context.Context, maxDur time.Duration) (context.Context, context.CancelFunc) {
		if dl, ok := parent.Deadline(); ok {
			rem := time.Until(dl)
			if rem > 0 && rem/2 < maxDur {
				maxDur = rem / 2
			}
		}
		if maxDur < time.Second {
			maxDur = time.Second
		}
		return context.WithTimeout(parent, maxDur)
	}
	reqCtx := ctx
	var reqCancel context.CancelFunc
	if cfg.StalledCheck {
		reqCtx, reqCancel = attemptBudget(ctx, 10*time.Second)
	}
	body, _, m, err := client.Do(reqCtx, http.MethodGet, target, map[string]string{
		"Accept": "text/html,application/xhtml+xml",
	}, "", 2*1024*1024, 3)
	if reqCancel != nil {
		reqCancel()
	}
	applyMetrics(&res, m)
	if err != nil {
		verdict, detail, code := classifyTransportErr(err)
		// Only run stalled-tunnel verification on genuine transport/no-HTTP-status
		// failures, never on body-too-large / redirect errors / parent cancellation.
		if code == ExitLocalError || !cfg.StalledCheck || m.HTTPCode != 0 || errors.Is(ctx.Err(), context.Canceled) {
			res.Verdict, res.Detail, res.ExitCode = verdict, detail, code
			return res
		}
		backupURL := cfg.StalledBackupURL
		if backupURL == "" {
			backupURL = "https://cp.cloudflare.com/generate_204"
		}
		bCtx, bCancel := attemptBudget(ctx, 8*time.Second)
		_, _, bm, berr := client.Do(bCtx, http.MethodGet, backupURL, nil, "", 64*1024, 0)
		bCancel()
		if berr == nil && bm.HTTPCode == http.StatusNoContent {
			body, _, m, err = client.Do(ctx, http.MethodGet, target, map[string]string{
				"Accept": "text/html,application/xhtml+xml",
			}, "", 2*1024*1024, 3)
			applyMetrics(&res, m)
			if err != nil {
				if m.HTTPCode == 0 && !errors.Is(ctx.Err(), context.Canceled) {
					res.Verdict = "stalled-tunnel"
					res.Detail = "youtube-000-cf-204"
					res.ExitCode = ExitLocalError
					return res
				}
				res.Verdict, res.Detail, res.ExitCode = classifyTransportErr(err)
				return res
			}
			if m.HTTPCode == 0 {
				res.Verdict = "stalled-tunnel"
				res.Detail = "youtube-000-cf-204"
				res.ExitCode = ExitLocalError
				return res
			}
		} else {
			res.Verdict, res.Detail, res.ExitCode = verdict, detail, code
			return res
		}
	}
	if m.HTTPCode >= 500 || m.HTTPCode == 429 || m.HTTPCode == 0 {
		res.Verdict = "inconclusive"
		res.Detail = fmt.Sprintf("http-%d", m.HTTPCode)
		res.ExitCode = ExitInconclusive
		return res
	}
	text := string(body)
	if strings.Contains(text, "/sorry/index") || strings.Contains(text, "g-recaptcha") {
		res.Verdict = "youtube-captcha"
		res.Detail = "captcha-detected"
		res.ExitCode = ExitCaptcha
		return res
	}
	match := reYouTubeGL.FindStringSubmatch(text)
	if len(match) < 2 {
		res.Verdict = "inconclusive"
		res.Detail = "gl-not-found"
		res.ExitCode = ExitInconclusive
		return res
	}
	gl := strings.ToUpper(match[1])
	res.GL = gl

	if cfg.SeekGLRU {
		if gl == "RU" {
			res.OK = true
			res.Verdict = "ok"
			res.Detail = "gl-RU"
			res.ExitCode = ExitOK
			return res
		}
		res.Verdict = "not-gl-ru"
		res.Detail = "gl-" + gl
		res.ExitCode = ExitMismatch
		return res
	}

	if regionInList(gl, cfg.DenyRegions) {
		res.Verdict = "google-denied"
		res.Detail = "denied-" + gl
		res.ExitCode = ExitFailed
		return res
	}

	sr := strings.ToUpper(strings.TrimSpace(cfg.ServerRegion))
	if len(sr) == 2 && sr != gl {
		res.Verdict = "country-mismatch"
		res.Detail = fmt.Sprintf("gl-%s-vs-server-%s", gl, sr)
		res.ExitCode = ExitMismatch
		return res
	}

	res.OK = true
	res.Verdict = "ok"
	res.Detail = "gl-" + gl
	res.ExitCode = ExitOK
	return res
}

func probeGemini(ctx context.Context, client *ProbeClient, cfg ProbeConfig) ProbeResult {
	res := newBaseResult("gemini", client.Profile)
	appURL := cfg.GeminiAppURL
	if appURL == "" {
		appURL = "https://gemini.google.com/app"
	}
	body, resp, m, err := client.Do(ctx, http.MethodGet, appURL, map[string]string{
		"Accept": "text/html,application/xhtml+xml",
	}, "", 2*1024*1024, 3)
	applyMetrics(&res, m)
	if err != nil {
		res.Verdict, res.Detail, res.ExitCode = classifyTransportErr(err)
		return res
	}
	if m.HTTPCode >= 500 || m.HTTPCode == 429 || m.HTTPCode == 0 {
		res.Verdict = "inconclusive"
		res.Detail = fmt.Sprintf("http-%d", m.HTTPCode)
		res.ExitCode = ExitInconclusive
		return res
	}
	if resp != nil && resp.Request != nil && strings.Contains(resp.Request.URL.Path, "/sorry") {
		res.Verdict = "gemini-refused"
		res.Detail = "redirect-sorry"
		res.ExitCode = ExitFailed
		return res
	}
	html := string(body)
	if strings.Contains(html, "not available in your country") || strings.Contains(html, "/sorry/index") {
		res.Verdict = "gemini-refused"
		res.Detail = "geo-refused"
		res.ExitCode = ExitFailed
		return res
	}
	blMatch := reGeminiBL.FindStringSubmatch(html)
	sidMatch := reGeminiSID.FindStringSubmatch(html)
	if len(blMatch) < 2 || len(sidMatch) < 2 {
		res.Verdict = "inconclusive"
		res.Detail = "tokens-missing"
		res.ExitCode = ExitInconclusive
		return res
	}

	apiBase := cfg.GeminiAPIURL
	if apiBase == "" {
		apiBase = "https://gemini.google.com/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate"
	}
	q := url.Values{}
	q.Set("bl", blMatch[1])
	q.Set("f.sid", sidMatch[1])
	q.Set("hl", "en")
	q.Set("_reqid", "100001")
	q.Set("rt", "c")
	apiURL := apiBase + "?" + q.Encode()

	form := url.Values{}
	form.Set("f.req", `[null,"[[\"hi\"],null,null]"]`)

	apiBody, _, m2, err := client.Do(ctx, http.MethodPost, apiURL, map[string]string{
		"Content-Type": "application/x-www-form-urlencoded;charset=UTF-8",
		"Origin":       "https://gemini.google.com",
		"Referer":      "https://gemini.google.com/",
	}, form.Encode(), 512*1024, 1)
	res.HTTPCode = m2.HTTPCode
	res.BytesRead += m2.BytesRead
	res.TotalMs += m2.TotalMs
	if m2.ALPN != "" {
		res.ALPN = m2.ALPN
	}
	if err != nil {
		res.Verdict, res.Detail, res.ExitCode = classifyTransportErr(err)
		return res
	}
	if m2.HTTPCode >= 500 || m2.HTTPCode == 429 || m2.HTTPCode == 0 {
		res.Verdict = "inconclusive"
		res.Detail = fmt.Sprintf("api-http-%d", m2.HTTPCode)
		res.ExitCode = ExitInconclusive
		return res
	}
	apiText := string(apiBody)
	if reGeminiError1060.MatchString(apiText) {
		res.Verdict = "gemini-refused"
		res.Detail = "error-1060"
		res.ExitCode = ExitFailed
		return res
	}
	if m2.HTTPCode == http.StatusOK && strings.Contains(apiText, "SWML_DESCRIPTION") {
		res.OK = true
		res.Verdict = "ok"
		res.Detail = "gemini-ok"
		res.ExitCode = ExitOK
		return res
	}
	res.Verdict = "inconclusive"
	res.Detail = "unexpected-stream"
	res.ExitCode = ExitInconclusive
	return res
}

func probeAIStudio(ctx context.Context, client *ProbeClient, cfg ProbeConfig) ProbeResult {
	res := newBaseResult("aistudio", client.Profile)
	target := cfg.AIStudioURL
	if target == "" {
		target = "https://aistudio.google.com/"
	}
	body, resp, m, err := client.Do(ctx, http.MethodGet, target, map[string]string{
		"Accept": "text/html,application/xhtml+xml",
	}, "", 512*1024, 3)
	applyMetrics(&res, m)
	if err != nil {
		res.Verdict, res.Detail, res.ExitCode = classifyTransportErr(err)
		return res
	}
	if m.HTTPCode >= 500 || m.HTTPCode == 429 || m.HTTPCode == 0 {
		res.Verdict = "inconclusive"
		res.Detail = fmt.Sprintf("http-%d", m.HTTPCode)
		res.ExitCode = ExitInconclusive
		return res
	}
	finalURL := ""
	if resp != nil && resp.Request != nil && resp.Request.URL != nil {
		finalURL = strings.ToLower(resp.Request.URL.String())
	}
	text := strings.ToLower(string(body))
	if strings.Contains(finalURL, "available_regions") ||
		strings.Contains(finalURL, "available-regions") ||
		strings.Contains(text, "available_regions") ||
		strings.Contains(text, "available-regions") ||
		strings.Contains(text, "not available in your country") ||
		strings.Contains(text, "region not supported") {
		res.Verdict = "aistudio-refused"
		res.Detail = "geo-refused"
		res.ExitCode = ExitFailed
		return res
	}
	if m.HTTPCode != http.StatusOK {
		res.Verdict = "inconclusive"
		res.Detail = fmt.Sprintf("unexpected-http-%d", m.HTTPCode)
		res.ExitCode = ExitInconclusive
		return res
	}
	res.OK = true
	res.Verdict = "ok"
	res.Detail = fmt.Sprintf("http-%d", m.HTTPCode)
	res.ExitCode = ExitOK
	return res
}

func probeCustom(ctx context.Context, client *ProbeClient, cfg ProbeConfig) ProbeResult {
	res := newBaseResult("custom", client.Profile)
	if err := ValidateCustomURL(cfg.URL); err != nil {
		res.Verdict = "local-error"
		res.Detail = "invalid-custom-url"
		res.ExitCode = ExitLocalError
		return res
	}
	expectCode := cfg.ExpectCode
	if expectCode < 100 || expectCode > 599 {
		expectCode = 200
	}
	body, _, m, err := client.Do(ctx, http.MethodGet, cfg.URL, nil, "", 256*1024, 0)
	applyMetrics(&res, m)
	if err != nil {
		res.Verdict, res.Detail, res.ExitCode = classifyTransportErr(err)
		return res
	}
	if m.HTTPCode >= 500 && expectCode < 500 {
		res.Verdict = "inconclusive"
		res.Detail = fmt.Sprintf("http-%d", m.HTTPCode)
		res.ExitCode = ExitInconclusive
		return res
	}
	codeOK := m.HTTPCode == expectCode
	substrOK := cfg.ExpectSubstr == "" || strings.Contains(string(body), cfg.ExpectSubstr)
	if codeOK && substrOK {
		res.OK = true
		res.Verdict = "ok"
		res.Detail = fmt.Sprintf("http-%d", m.HTTPCode)
		res.ExitCode = ExitOK
		return res
	}
	detail := fmt.Sprintf("http-%d-expected-%d", m.HTTPCode, expectCode)
	if codeOK && !substrOK {
		detail = "substr-missing"
	}
	if cfg.Rotate {
		res.Verdict = "custom-failed"
		res.Detail = detail
		res.ExitCode = ExitFailed
		return res
	}
	res.OK = true
	res.Verdict = "custom-warn"
	res.Detail = detail
	res.ExitCode = ExitOK
	return res
}

func probeDiag(ctx context.Context, client *ProbeClient, cfg ProbeConfig) ProbeResult {
	res := newBaseResult("diag", client.Profile)
	target := cfg.URL
	if target == "" {
		target = cfg.DiagURL
	}
	if target == "" {
		target = "https://www.gstatic.com/generate_204"
	}
	if err := ValidateCustomURL(target); err != nil {
		res.Verdict = "local-error"
		res.Detail = "invalid-diag-url"
		res.ExitCode = ExitLocalError
		return res
	}
	_, _, m, err := client.Do(ctx, http.MethodGet, target, nil, "", 64*1024, 2)
	applyMetrics(&res, m)
	if err != nil {
		res.Verdict, res.Detail, res.ExitCode = classifyTransportErr(err)
		return res
	}
	res.OK = m.HTTPCode >= 200 && m.HTTPCode < 400
	if res.OK {
		res.Verdict = "ok"
		res.Detail = fmt.Sprintf("http-%d-%s", m.HTTPCode, m.ALPN)
		res.ExitCode = ExitOK
	} else {
		res.Verdict = "inconclusive"
		res.Detail = fmt.Sprintf("http-%d", m.HTTPCode)
		res.ExitCode = ExitInconclusive
	}
	return res
}
