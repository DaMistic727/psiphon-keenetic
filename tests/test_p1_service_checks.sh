#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (P1-2): Modular POSIX service-aware health checks
# (sbin/psiphon-check-youtube, sbin/psiphon-check-gemini, sbin/psiphon-check-custom),
# independent config flags/intervals, contradiction validation (SEEK_GL_RU vs
# Gemini/AIStudio/RU), and zero curl-impersonate dependency.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

run_check_script() {
    _rcs_bin=$1
    shift
    "$_rcs_bin" "$@" > "$ROOT/chk.out" 2> "$ROOT/chk.err"
    CHK_RC=$?
    return 0
}

create_root

# ---------------------------------------------------------------------------
# 1. psiphon-check-youtube: GL, country-mismatch, denied, stalled, 503,
#    SEEK_GL_RU, captcha (skipping /shorts/), comments warning vs rotate
# ---------------------------------------------------------------------------
printf '\n--- psiphon-check-youtube ---\n'
reset_runtime
YT_BIN="$PREFIX/sbin/psiphon-check-youtube"

# Healthy matching serverRegion
curl_conf_reset
curl_conf_set google_gl=DE
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --server-region DE --deny "RU BY"
assert_rc "youtube healthy DE matches serverRegion DE (rc=0)" 0 "$CHK_RC"
assert_contains "youtube ok verdict" "$(cat "$ROOT/chk.out")" "verdict=ok"

# Country mismatch (serverRegion=DE, YouTube GL=US) -> exit 1
curl_conf_reset
curl_conf_set google_gl=US
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --server-region DE --deny "RU BY"
assert_rc "youtube country-mismatch exits 1" 1 "$CHK_RC"
assert_contains "youtube country-mismatch verdict" "$(cat "$ROOT/chk.out")" "verdict=country-mismatch"

# Denied country -> exit 4
curl_conf_reset
curl_conf_set google_gl=RU
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "youtube denied RU exits 4" 4 "$CHK_RC"
assert_contains "youtube denied verdict" "$(cat "$ROOT/chk.out")" "verdict=google-denied"

# HTTP 503 from YouTube -> inconclusive (exit 2, NEVER rotates)
curl_conf_reset
curl_conf_set google_http=503
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "youtube HTTP 503 exits 2 (inconclusive)" 2 "$CHK_RC"
assert_contains "youtube 503 verdict inconclusive" "$(cat "$ROOT/chk.out")" "verdict=inconclusive"

# Stalled tunnel: YouTube gives rc=28 (HTTP 000) twice while cloudflare generate_204=204 -> exit 5
curl_conf_reset
curl_conf_set google_rc=28
curl_conf_set live_rc=0
curl_conf_set live_code=204
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "youtube stalled tunnel exits 5" 5 "$CHK_RC"
assert_contains "youtube stalled verdict" "$(cat "$ROOT/chk.out")" "verdict=stalled-tunnel"

# SEEK_GL_RU=1: GL=RU -> ok (0); GL=DE -> not-gl-ru (1)
curl_conf_reset
curl_conf_set google_gl=RU
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --seek-gl-ru 1 --deny ""
assert_rc "youtube SEEK_GL_RU=1 with GL=RU exits 0" 0 "$CHK_RC"
curl_conf_set google_gl=DE
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --seek-gl-ru 1 --deny ""
assert_rc "youtube SEEK_GL_RU=1 with GL=DE exits 1" 1 "$CHK_RC"
assert_contains "youtube not-gl-ru verdict" "$(cat "$ROOT/chk.out")" "verdict=not-gl-ru"

# Captcha check: RSS contains /shorts/ first, then /watch?v=dQw4w9WgXcQ; /watch redirects to /sorry/ -> exit 3
curl_conf_reset
curl_conf_set google_gl=DE
curl_conf_set 'yt_rss_body=<feed><link href="https://www.youtube.com/shorts/SHORT123456"/><link href="https://www.youtube.com/watch?v=dQw4w9WgXcQ"/></feed>'
curl_conf_set yt_watch_http=302
curl_conf_set 'yt_watch_loc=https://www.google.com/sorry/index?continue=yt'
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --server-region DE --captcha 1
assert_rc "youtube captcha redirect exits 3" 3 "$CHK_RC"
assert_contains "youtube captcha verdict" "$(cat "$ROOT/chk.out")" "verdict=youtube-captcha"
assert_contains "captcha skipped /shorts/ and fetched /watch?v=dQw4w9WgXcQ" "$(cat "$MOCK_CURL_DIR/calls.log")" "watch?v=dQw4w9WgXcQ"

# Comments check: HTTP 403 + /sorry/ -> warning only (rc=0) by default, rc=3 when --comments-rotate 1
curl_conf_reset
curl_conf_set google_gl=DE
curl_conf_set 'yt_rss_body=<feed><link href="https://www.youtube.com/watch?v=dQw4w9WgXcQ"/></feed>'
curl_conf_set yt_comments_http=403
curl_conf_set 'yt_comments_body=Our systems have detected automated queries /sorry/'
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --server-region DE --comments 1 --comments-rotate 0
assert_rc "youtube comments 403 default does not fail (rc=0 warn)" 0 "$CHK_RC"
assert_contains "youtube comments warn verdict" "$(cat "$ROOT/chk.out")" "verdict=ok-comments-warn"
run_check_script "$YT_BIN" --socks 127.0.0.1:10810 --server-region DE --comments 1 --comments-rotate 1
assert_rc "youtube comments 403 with comments-rotate=1 exits 3" 3 "$CHK_RC"

# ---------------------------------------------------------------------------
# 2. psiphon-check-gemini: SWML_DESCRIPTION ok, 1060 refused, /sorry + Search
#    en-RU denied, /sorry + en-NL/en inconclusive, AI Studio region check
# ---------------------------------------------------------------------------
printf '\n--- psiphon-check-gemini & aistudio ---\n'
GEM_BIN="$PREFIX/sbin/psiphon-check-gemini"

# Healthy Gemini
curl_conf_reset
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "gemini SWML_DESCRIPTION exits 0" 0 "$CHK_RC"
assert_contains "gemini ok verdict" "$(cat "$ROOT/chk.out")" "verdict=ok"

# Gemini error 1060 (open prefix [1060,null,"..."]) -> exit 1
curl_conf_reset
curl_conf_set 'gem_stream_body=["er",null,null,null,null,400,null,[["type.googleapis.com/BardErrorInfo",[1060,null,"region"]]]]'
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "gemini error 1060 exits 1" 1 "$CHK_RC"
assert_contains "gemini 1060 verdict" "$(cat "$ROOT/chk.out")" "verdict=gemini-refused"

# Gemini /sorry + Google Search lang="en-RU" -> denied (exit 4)
curl_conf_reset
curl_conf_set gem_stream_http=302
curl_conf_set 'gem_stream_loc=https://www.google.com/sorry/index'
curl_conf_set 'gsearch_body=<html lang="en-RU"></html>'
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "gemini /sorry + search en-RU exits 4 (denied)" 4 "$CHK_RC"
assert_contains "gemini denied verdict" "$(cat "$ROOT/chk.out")" "verdict=gemini-denied"

# Gemini /sorry + Google Search lang="en-NL" -> inconclusive (exit 2)
curl_conf_reset
curl_conf_set gem_stream_http=302
curl_conf_set 'gem_stream_loc=https://www.google.com/sorry/index'
curl_conf_set 'gsearch_body=<html lang="en-NL"></html>'
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "gemini /sorry + search en-NL exits 2 (inconclusive)" 2 "$CHK_RC"

# Gemini /sorry + bare lang="en" -> inconclusive (exit 2)
curl_conf_reset
curl_conf_set gem_stream_http=302
curl_conf_set 'gem_stream_loc=https://www.google.com/sorry/index'
curl_conf_set 'gsearch_body=<html lang="en"></html>'
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "gemini /sorry + bare lang=en exits 2 (inconclusive)" 2 "$CHK_RC"

# Missing tokens on /app -> inconclusive (exit 2)
curl_conf_reset
curl_conf_set 'gem_app_body=<html>maintenance</html>'
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --deny "RU BY"
assert_rc "gemini missing app tokens exits 2 (inconclusive)" 2 "$CHK_RC"

# AI Studio: healthy -> 0; redirect to available_regions -> 1; HTTP 503 -> 2
curl_conf_reset
curl_conf_set aistudio_http=200
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --gemini 0 --aistudio 1
assert_rc "aistudio 200 exits 0" 0 "$CHK_RC"

curl_conf_reset
curl_conf_set aistudio_http=302
curl_conf_set 'aistudio_loc=https://ai.google.dev/available_regions'
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --gemini 0 --aistudio 1
assert_rc "aistudio available_regions redirect exits 1 (refused)" 1 "$CHK_RC"
assert_contains "aistudio refused verdict" "$(cat "$ROOT/chk.out")" "verdict=aistudio-refused"

curl_conf_reset
curl_conf_set aistudio_http=503
run_check_script "$GEM_BIN" --socks 127.0.0.1:10810 --gemini 0 --aistudio 1
assert_rc "aistudio HTTP 503 exits 2 (inconclusive)" 2 "$CHK_RC"

# ---------------------------------------------------------------------------
# 3. psiphon-check-custom: strict URL validation, grep -F, rotate vs warn
# ---------------------------------------------------------------------------
printf '\n--- psiphon-check-custom ---\n'
CUST_BIN="$PREFIX/sbin/psiphon-check-custom"

# Reject http:// and shell injection payloads without running curl
rm -f "$MOCK_CURL_DIR/calls.log"
run_check_script "$CUST_BIN" --socks 127.0.0.1:10810 --url "http://custom.example.test/health"
assert_rc "custom rejects non-https URL (rc=5)" 5 "$CHK_RC"
# shellcheck disable=SC2016  # literal shell-injection payload
run_check_script "$CUST_BIN" --socks 127.0.0.1:10810 --url 'https://custom.example.test/$(id)'
assert_rc "custom rejects shell metacharacters in URL (rc=5)" 5 "$CHK_RC"
run_check_script "$CUST_BIN" --socks 127.0.0.1:10810 --url "https://custom.example.test/a;rm -rf /"
assert_rc "custom rejects semicolon/space in URL (rc=5)" 5 "$CHK_RC"
if [ ! -f "$MOCK_CURL_DIR/calls.log" ]; then
    pass "invalid custom URLs made zero curl calls"
else
    fail "invalid custom URL invoked curl!"
fi

# Valid HTTPS URL + code + fixed substring
curl_conf_reset
curl_conf_set custom_http=200
curl_conf_set custom_body='status: OK-HEALTHY [v1]'
run_check_script "$CUST_BIN" --socks 127.0.0.1:10810 \
    --url "https://custom.example.test/health" --expect-code 200 --expect-substr 'OK-HEALTHY [v1]'
assert_rc "custom valid URL + fixed substring exits 0" 0 "$CHK_RC"

# Substring mismatch: rotate=0 -> rc=0 (custom-warn), rotate=1 -> rc=1 (custom-failed)
run_check_script "$CUST_BIN" --socks 127.0.0.1:10810 \
    --url "https://custom.example.test/health" --expect-code 200 --expect-substr "MISSING" --rotate 0
assert_rc "custom mismatch with rotate=0 exits 0 (warn)" 0 "$CHK_RC"
assert_contains "custom warn verdict" "$(cat "$ROOT/chk.out")" "verdict=custom-warn"
run_check_script "$CUST_BIN" --socks 127.0.0.1:10810 \
    --url "https://custom.example.test/health" --expect-code 200 --expect-substr "MISSING" --rotate 1
assert_rc "custom mismatch with rotate=1 exits 1 (failed)" 1 "$CHK_RC"

# External HTTP 503 when expecting 200 -> inconclusive (exit 2)
curl_conf_reset
curl_conf_set custom_http=503
run_check_script "$CUST_BIN" --socks 127.0.0.1:10810 \
    --url "https://custom.example.test/health" --expect-code 200 --rotate 1
assert_rc "custom external 503 exits 2 (inconclusive)" 2 "$CHK_RC"

# ---------------------------------------------------------------------------
# 4. Config keys, profiles (generic/youtube/gemini/aistudio/ai/custom) &
#    contradiction checks (SEEK_GL_RU vs Gemini/AIStudio/DENY_REGIONS)
# ---------------------------------------------------------------------------
printf '\n--- config set & contradiction checks for P1-2 service keys ---\n'
reset_runtime
for _prof in lite generic google youtube gemini aistudio ai custom; do
    run_cli config set WATCHDOG_PROFILE "$_prof"
    assert_rc "WATCHDOG_PROFILE accepts $_prof" 0 "$WD_RC"
done
run_cli config set WATCHDOG_PROFILE bogus
assert_rc "WATCHDOG_PROFILE rejects bogus" 2 "$WD_RC"

run_cli config set CHECK_YOUTUBE 1
assert_rc "CHECK_YOUTUBE=1 accepted" 0 "$WD_RC"
run_cli config set CHECK_GEMINI 1
assert_rc "CHECK_GEMINI=1 accepted" 0 "$WD_RC"
run_cli config set CHECK_AISTUDIO 1
assert_rc "CHECK_AISTUDIO=1 accepted" 0 "$WD_RC"
run_cli config set CHECK_CUSTOM 1
assert_rc "CHECK_CUSTOM=1 accepted" 0 "$WD_RC"
run_cli config set CUSTOM_CHECK_URL "https://custom.example.test/health"
assert_rc "CUSTOM_CHECK_URL valid https accepted" 0 "$WD_RC"
run_cli config set CUSTOM_CHECK_URL "http://insecure.example.test/"
assert_rc "CUSTOM_CHECK_URL http rejected" 2 "$WD_RC"

# Contradiction: SEEK_GL_RU=1 rejected while CHECK_GEMINI=1 or RU in DENY_REGIONS
run_cli config set SEEK_GL_RU 1
assert_rc "SEEK_GL_RU=1 rejected while CHECK_GEMINI=1 / RU denied" 2 "$WD_RC"

run_cli config set CHECK_GEMINI 0
run_cli config set CHECK_AISTUDIO 0
run_cli config set DENY_REGIONS "BY IR"
run_cli config set SEEK_GL_RU 1
assert_rc "SEEK_GL_RU=1 accepted when Gemini/AIStudio off and RU not denied" 0 "$WD_RC"

run_cli config set CHECK_GEMINI 1
assert_rc "CHECK_GEMINI=1 rejected while SEEK_GL_RU=1" 2 "$WD_RC"

finish_tests
