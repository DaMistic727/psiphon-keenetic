package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// SOCKS5CheckResult is the structured outcome of a local RFC 1928 method
// negotiation check. It never opens an upstream CONNECT request, so it works
// with WAN unavailable and cannot depend on remote Psiphon servers.
type SOCKS5CheckResult struct {
	OK         bool
	Stage      string
	Reason     string
	Detail     string
	ExitCode   int
	DurationMs int64
	DeadlineMs int64
	Reply      string
}

func socks5CheckResult(ok bool, stage, reason, detail string, code int, start time.Time, deadline time.Duration) SOCKS5CheckResult {
	return SOCKS5CheckResult{
		OK:         ok,
		Stage:      stage,
		Reason:     reason,
		Detail:     detail,
		ExitCode:   code,
		DurationMs: time.Since(start).Milliseconds(),
		DeadlineMs: deadline.Milliseconds(),
	}
}

func isLoopbackHost(host string) bool {
	host = strings.TrimSpace(strings.Trim(host, "[]"))
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

// ValidateLocalSOCKSAddr validates a local loopback host:port target.
func ValidateLocalSOCKSAddr(addr string) error {
	if err := ValidateSocksAddr(addr); err != nil {
		return err
	}
	host, _, _ := net.SplitHostPort(strings.TrimSpace(addr))
	if !isLoopbackHost(host) {
		return fmt.Errorf("invalid local socks5 address %q: host must be loopback", addr)
	}
	return nil
}

func classifyTimeout(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	var ne net.Error
	if errors.As(err, &ne) && ne.Timeout() {
		return true
	}
	return false
}

func classifyStageTimeout(ctx context.Context, err error, deadline time.Time) bool {
	if classifyTimeout(err) || !time.Now().Before(deadline) {
		return true
	}
	return errors.Is(ctx.Err(), context.DeadlineExceeded)
}

// CheckSOCKS5 performs a strict RFC 1928 method negotiation (VER/NMETHODS/
// METHODS -> VER/METHOD) against a local loopback SOCKS5 listener. Every
// connect/write/read operation shares one absolute deadline.
func CheckSOCKS5(ctx context.Context, addr string, timeout time.Duration) SOCKS5CheckResult {
	start := time.Now()
	if timeout <= 0 {
		timeout = 2 * time.Second
	}
	addr = strings.TrimSpace(addr)
	if err := ValidateLocalSOCKSAddr(addr); err != nil {
		return socks5CheckResult(false, "config", "invalid-address", "socks5-invalid-address", ExitLocalError, start, timeout)
	}
	deadline := start.Add(timeout)
	if dl, ok := ctx.Deadline(); ok && dl.Before(deadline) {
		deadline = dl
	}
	if !deadline.After(time.Now()) {
		return socks5CheckResult(false, "connect", "timeout", "socks5-connect-timeout", ExitInconclusive, start, timeout)
	}

	dialer := &net.Dialer{Timeout: time.Until(deadline)}
	conn, err := dialer.DialContext(ctx, "tcp", addr)
	if err != nil {
		stage := "connect"
		reason := "connect-failed"
		detail := "socks5-connect-failed"
		code := ExitInconclusive
		switch {
		case classifyStageTimeout(ctx, err, deadline):
			reason, detail = "timeout", "socks5-connect-timeout"
		case errors.Is(err, syscall.ECONNREFUSED):
			reason, detail = "refused", "socks5-connect-refused"
		case errors.Is(err, context.Canceled) || errors.Is(ctx.Err(), context.Canceled):
			reason, detail = "cancelled", "socks5-connect-cancelled"
		}
		return socks5CheckResult(false, stage, reason, detail, code, start, timeout)
	}
	defer conn.Close()

	// Ensure a cancelled context also unblocks an in-flight read/write.
	done := make(chan struct{})
	defer close(done)
	go func() {
		select {
		case <-ctx.Done():
			_ = conn.Close()
		case <-done:
		}
	}()

	if err := conn.SetDeadline(deadline); err != nil {
		return socks5CheckResult(false, "connect", "deadline-failed", "socks5-deadline-failed", ExitLocalError, start, timeout)
	}

	// Greeting: VER=5, NMETHODS=1, METHODS=[NO AUTHENTICATION REQUIRED].
	greeting := []byte{0x05, 0x01, 0x00}
	written := 0
	for written < len(greeting) {
		n, werr := conn.Write(greeting[written:])
		if n > 0 {
			written += n
		}
		if werr != nil {
			stage := "write"
			reason := "write-failed"
			detail := "socks5-write-failed"
			code := ExitFailed
			switch {
			case classifyStageTimeout(ctx, werr, deadline):
				reason, detail = "timeout", "socks5-write-timeout"
				code = ExitInconclusive
			case errors.Is(werr, context.Canceled) || errors.Is(ctx.Err(), context.Canceled):
				reason, detail = "cancelled", "socks5-write-cancelled"
				code = ExitInconclusive
			}
			return socks5CheckResult(false, stage, reason, detail, code, start, timeout)
		}
	}

	// Reply: VER + METHOD, exactly two bytes.
	reply := make([]byte, 2)
	if _, err := io.ReadFull(conn, reply); err != nil {
		stage := "read"
		reason := "read-failed"
		detail := "socks5-read-failed"
		code := ExitFailed
		switch {
		case classifyStageTimeout(ctx, err, deadline):
			reason, detail = "timeout", "socks5-read-timeout"
			code = ExitInconclusive
		case errors.Is(err, io.EOF):
			reason, detail = "eof", "socks5-eof"
		case errors.Is(err, io.ErrUnexpectedEOF):
			reason, detail = "short-read", "socks5-short-read"
		case errors.Is(err, context.Canceled) || errors.Is(ctx.Err(), context.Canceled):
			reason, detail = "cancelled", "socks5-read-cancelled"
			code = ExitInconclusive
		}
		return socks5CheckResult(false, stage, reason, detail, code, start, timeout)
	}

	res := socks5CheckResult(false, "validate", "protocol-error", "socks5-bad-version", ExitFailed, start, timeout)
	res.Reply = fmt.Sprintf("%02x%02x", reply[0], reply[1])
	if reply[0] != 0x05 {
		res.Reason = "bad-version"
		res.Detail = "socks5-bad-version"
		return res
	}
	switch reply[1] {
	case 0x00:
		res.OK = true
		res.Stage = "validate"
		res.Reason = "no-auth"
		res.Detail = "socks5-method-noauth"
		res.ExitCode = ExitOK
		return res
	case 0xff:
		res.Reason = "no-acceptable-method"
		res.Detail = "socks5-method-no-acceptable"
		return res
	default:
		res.Reason = "unsupported-method"
		res.Detail = "socks5-unsupported-method-" + strconv.Itoa(int(reply[1]))
		return res
	}
}
