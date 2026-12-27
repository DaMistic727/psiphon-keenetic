package main

import (
	"context"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	utls "github.com/refraction-networking/utls"
	"golang.org/x/net/http2"
	"golang.org/x/net/proxy"
	"golang.org/x/net/publicsuffix"
)

// ProbeMetrics records measured network/protocol telemetry for a request.
type ProbeMetrics struct {
	TLSProfile string
	ALPN       string
	TLSMs      int64
	TTFBMs     int64
	TotalMs    int64
	HTTPCode   int
	BytesRead  int64
}

// ProbeClient executes HTTPS requests strictly over a SOCKS5 proxy using uTLS
// (with HTTP/2 when negotiated via ALPN, falling back to HTTP/1.1).
// It never uses environment proxy variables and never falls back to direct WAN.
type ProbeClient struct {
	SocksAddr   string
	Profile     string
	RootCAs     *x509.CertPool
	UserAgent   string
	Jar         http.CookieJar
	DialTimeout time.Duration
}

// ValidateSocksAddr checks that addr is a valid host:port with numeric port 1..65535.
func ValidateSocksAddr(addr string) error {
	addr = strings.TrimSpace(addr)
	if addr == "" || strings.Contains(addr, "://") {
		return errors.New("invalid socks5 address: expected host:port")
	}
	host, portStr, err := net.SplitHostPort(addr)
	if err != nil || host == "" {
		return fmt.Errorf("invalid socks5 address %q: %w", addr, err)
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1 || port > 65535 {
		return fmt.Errorf("invalid socks5 port %q", portStr)
	}
	return nil
}

// randomizedClientHelloID returns a HelloRandomizedALPN ClientHelloID with
// consistent TLS 1.3 key_share / supported_groups weights.
//
// In utls v1.8.2 generateRandomizedSpec(), SupportedCurves flips
// CurveIDs_Append_X25519 (0.71) for X25519MLKEM768 independently of
// KeyShare_Append_RandomGroups (0.50). Whenever X25519MLKEM768 is advertised
// in supported_groups without a matching key_share (~14% of handshakes), modern
// TLS 1.3 servers send a HelloRetryRequest for X25519MLKEM768, which utls
// v1.8.2 rejects with alertInternalError ("tls: CurvePreferences includes
// unsupported curve"). Setting both weights to 1.0 (with
// FirstKeyShare_Set_CurveP256=0.0) keeps post-quantum X25519MLKEM768 enabled
// without triggering unsupported HRR, while HelloRandomizedALPN consistently
// advertises ALPN ["h2", "http/1.1"] and still randomizes ciphers, extension
// order, signature algorithms, and optional extensions per connection.
func randomizedClientHelloID() utls.ClientHelloID {
	id := utls.HelloRandomizedALPN
	w := utls.DefaultWeights
	w.TLSVersMax_Set_VersionTLS13 = 1.0
	w.CurveIDs_Append_X25519 = 1.0
	w.FirstKeyShare_Set_CurveP256 = 0.0
	w.KeyShare_Append_RandomGroups = 1.0
	id.Weights = &w
	return id
}

func clientHelloForProfile(profile string) (utls.ClientHelloID, string, error) {
	switch strings.ToLower(strings.TrimSpace(profile)) {
	case "", "chrome":
		return utls.HelloChrome_Auto, "chrome", nil
	case "firefox":
		return utls.HelloFirefox_Auto, "firefox", nil
	case "random", "randomized":
		return randomizedClientHelloID(), "random", nil
	default:
		return utls.ClientHelloID{}, "", fmt.Errorf("unsupported tls profile %q (expected chrome, firefox, or random)", profile)
	}
}

func defaultUserAgent(profile string) string {
	switch strings.ToLower(strings.TrimSpace(profile)) {
	case "firefox":
		return "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:132.0) Gecko/20100101 Firefox/132.0"
	default:
		return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
	}
}

// LoadRootCAs loads an optional custom CA bundle (PEM). When empty, returns nil
// so Go uses the system/SSL_CERT_FILE root pool.
func LoadRootCAs(caFile string) (*x509.CertPool, error) {
	if caFile == "" {
		caFile = os.Getenv("CURL_CA_BUNDLE")
	}
	if caFile == "" {
		return nil, nil
	}
	pemData, err := os.ReadFile(caFile)
	if err != nil {
		return nil, fmt.Errorf("read ca bundle %s: %w", caFile, err)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(pemData) {
		return nil, fmt.Errorf("no valid PEM certificates in %s", caFile)
	}
	return pool, nil
}

// NewProbeClient creates a strictly SOCKS5-only uTLS probe client.
func NewProbeClient(socksAddr, profile string, rootCAs *x509.CertPool, useCookies bool) (*ProbeClient, error) {
	if err := ValidateSocksAddr(socksAddr); err != nil {
		return nil, err
	}
	_, normProfile, err := clientHelloForProfile(profile)
	if err != nil {
		return nil, err
	}
	var jar http.CookieJar
	if useCookies {
		jar, err = cookiejar.New(&cookiejar.Options{PublicSuffixList: publicsuffix.List})
		if err != nil {
			return nil, fmt.Errorf("cookiejar init: %w", err)
		}
	}
	return &ProbeClient{
		SocksAddr:   socksAddr,
		Profile:     normProfile,
		RootCAs:     rootCAs,
		UserAgent:   defaultUserAgent(normProfile),
		Jar:         jar,
		DialTimeout: 10 * time.Second,
	}, nil
}

// dialUTLSOverSOCKS5 opens a TCP connection strictly via the configured SOCKS5
// proxy (passing domain names remotely to SOCKS5 — zero local DNS leak and zero
// direct WAN fallback), then performs a uTLS handshake.
func (c *ProbeClient) dialUTLSOverSOCKS5(ctx context.Context, targetAddr, serverName string) (*utls.UConn, string, int64, error) {
	helloID, _, err := clientHelloForProfile(c.Profile)
	if err != nil {
		return nil, "", 0, err
	}
	dialTimeout := c.DialTimeout
	if dialTimeout <= 0 {
		dialTimeout = 10 * time.Second
	}
	baseDialer := &net.Dialer{
		Timeout:   dialTimeout,
		KeepAlive: 0,
	}
	socksDialer, err := proxy.SOCKS5("tcp", c.SocksAddr, nil, baseDialer)
	if err != nil {
		return nil, "", 0, fmt.Errorf("socks5 init: %w", err)
	}
	ctxDialer, ok := socksDialer.(proxy.ContextDialer)
	if !ok {
		return nil, "", 0, errors.New("socks5 dialer does not implement ContextDialer")
	}

	rawConn, err := ctxDialer.DialContext(ctx, "tcp", targetAddr)
	if err != nil {
		return nil, "", 0, fmt.Errorf("socks5-connect-failed: %w", err)
	}

	// Ensure deadline from context is enforced during handshake.
	if deadline, has := ctx.Deadline(); has {
		_ = rawConn.SetDeadline(deadline)
	}

	tlsStart := time.Now()
	cfg := &utls.Config{
		ServerName:         serverName,
		RootCAs:            c.RootCAs,
		MinVersion:         utls.VersionTLS12,
		InsecureSkipVerify: false,
	}
	uconn := utls.UClient(rawConn, cfg, helloID)
	if err := uconn.HandshakeContext(ctx); err != nil {
		_ = rawConn.Close()
		return nil, "", 0, fmt.Errorf("tls-handshake-failed: %w", err)
	}
	tlsMs := time.Since(tlsStart).Milliseconds()
	alpn := uconn.ConnectionState().NegotiatedProtocol
	if alpn == "" {
		alpn = "http/1.1"
	}
	return uconn, alpn, tlsMs, nil
}

// Do performs a single HTTPS request (following up to maxRedirects HTTPS redirects
// strictly over the same SOCKS5-only uTLS transport) and reads at most maxBody bytes.
func (c *ProbeClient) Do(ctx context.Context, method, rawURL string, headers map[string]string, reqBody string, maxBody int64, maxRedirects int) ([]byte, *http.Response, ProbeMetrics, error) {
	metrics := ProbeMetrics{TLSProfile: c.Profile}
	startTotal := time.Now()

	curURL := rawURL
	curMethod := method
	curBody := reqBody

	for hop := 0; hop <= maxRedirects; hop++ {
		parsed, err := url.Parse(curURL)
		if err != nil || parsed.Scheme != "https" || parsed.Host == "" {
			return nil, nil, metrics, fmt.Errorf("invalid https url: %s", curURL)
		}
		host := parsed.Hostname()
		port := parsed.Port()
		if port == "" {
			port = "443"
		}
		targetAddr := net.JoinHostPort(host, port)

		var bodyReader io.Reader
		if curBody != "" {
			bodyReader = strings.NewReader(curBody)
		}
		req, err := http.NewRequestWithContext(ctx, curMethod, curURL, bodyReader)
		if err != nil {
			return nil, nil, metrics, err
		}
		req.Header.Set("User-Agent", c.UserAgent)
		req.Header.Set("Accept-Language", "en-US,en;q=0.9")
		for k, v := range headers {
			req.Header.Set(k, v)
		}
		if c.Jar != nil {
			for _, ck := range c.Jar.Cookies(parsed) {
				req.AddCookie(ck)
			}
		}

		uconn, alpn, tlsMs, err := c.dialUTLSOverSOCKS5(ctx, targetAddr, host)
		if err != nil {
			metrics.TotalMs = time.Since(startTotal).Milliseconds()
			return nil, nil, metrics, err
		}
		metrics.ALPN = alpn
		metrics.TLSMs = tlsMs

		reqStart := time.Now()
		resp, closeConn, err := c.roundTripOnConn(ctx, uconn, alpn, req)
		if err != nil {
			closeConn()
			metrics.TotalMs = time.Since(startTotal).Milliseconds()
			return nil, nil, metrics, err
		}
		metrics.TTFBMs = time.Since(reqStart).Milliseconds()
		metrics.HTTPCode = resp.StatusCode

		if c.Jar != nil {
			if cookies := resp.Cookies(); len(cookies) > 0 {
				c.Jar.SetCookies(parsed, cookies)
			}
		}

		// Handle redirect strictly over HTTPS & SOCKS5 when redirects are enabled.
		if isRedirectStatus(resp.StatusCode) && maxRedirects > 0 {
			loc := resp.Header.Get("Location")
			nextURL, parseErr := parsed.Parse(loc)
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
			_ = resp.Body.Close()
			closeConn()
			metrics.TotalMs = time.Since(startTotal).Milliseconds()
			if hop >= maxRedirects {
				return nil, resp, metrics, errors.New("too-many-redirects")
			}
			if loc == "" || parseErr != nil || nextURL.Scheme != "https" || nextURL.Host == "" {
				return nil, resp, metrics, errors.New("invalid-redirect")
			}
			curURL = nextURL.String()
			if resp.StatusCode == http.StatusSeeOther || ((resp.StatusCode == http.StatusMovedPermanently || resp.StatusCode == http.StatusFound) && curMethod == http.MethodPost) {
				curMethod = http.MethodGet
				curBody = ""
			}
			continue
		}

		limited := io.LimitReader(resp.Body, maxBody+1)
		body, readErr := io.ReadAll(limited)
		_ = resp.Body.Close()
		closeConn()

		metrics.BytesRead = int64(len(body))
		metrics.TotalMs = time.Since(startTotal).Milliseconds()
		if readErr != nil {
			return nil, resp, metrics, fmt.Errorf("body-read-failed: %w", readErr)
		}
		if int64(len(body)) > maxBody {
			return nil, resp, metrics, errors.New("body-too-large")
		}
		return body, resp, metrics, nil
	}
	metrics.TotalMs = time.Since(startTotal).Milliseconds()
	return nil, nil, metrics, errors.New("too-many-redirects")
}

func (c *ProbeClient) roundTripOnConn(ctx context.Context, uconn *utls.UConn, alpn string, req *http.Request) (*http.Response, func(), error) {
	if alpn == "h2" {
		t2 := &http2.Transport{}
		cc, err := t2.NewClientConn(uconn)
		if err != nil {
			return nil, func() { _ = uconn.Close() }, fmt.Errorf("h2-client-conn: %w", err)
		}
		resp, err := cc.RoundTrip(req.WithContext(ctx))
		cleanup := func() {
			_ = cc.Close()
			_ = uconn.Close()
		}
		if err != nil {
			return nil, cleanup, fmt.Errorf("h2-roundtrip: %w", err)
		}
		return resp, cleanup, nil
	}

	var once sync.Once
	tr := &http.Transport{
		Proxy:              nil, // Explicitly disabled: never honor env proxy
		DisableKeepAlives:  true,
		DisableCompression: false,
		DialContext: func(context.Context, string, string) (net.Conn, error) {
			return nil, errors.New("direct plaintext dial forbidden")
		},
		DialTLSContext: func(context.Context, string, string) (net.Conn, error) {
			var ret net.Conn
			once.Do(func() { ret = uconn })
			if ret == nil {
				return nil, errors.New("single-use uTLS connection already consumed")
			}
			return ret, nil
		},
	}
	resp, err := tr.RoundTrip(req.WithContext(ctx))
	cleanup := func() {
		tr.CloseIdleConnections()
		_ = uconn.Close()
	}
	if err != nil {
		return nil, cleanup, fmt.Errorf("h1-roundtrip: %w", err)
	}
	return resp, cleanup, nil
}

func isRedirectStatus(code int) bool {
	switch code {
	case http.StatusMovedPermanently, http.StatusFound, http.StatusSeeOther, http.StatusTemporaryRedirect, http.StatusPermanentRedirect:
		return true
	default:
		return false
	}
}
