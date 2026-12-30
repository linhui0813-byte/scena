package ui

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestQuitProtectionPolicy(t *testing.T) {
	now := time.Unix(100, 0)
	p := NewQuitProtectionPolicy(QuitProtectionWindow, func() time.Time { return now })

	if p.IsArmed() {
		t.Fatal("expected initial policy to be disarmed")
	}

	if got := p.HandleKeyboardQuit(); got != QuitActionHideAndArm {
		t.Fatalf("first Ctrl+Q: want QuitActionHideAndArm, got %v", got)
	}
	if !p.IsArmed() {
		t.Fatal("expected policy to be armed after first Ctrl+Q")
	}

	// Second press within 1.5s quits and disarms.
	now = now.Add(1200 * time.Millisecond)
	if got := p.HandleKeyboardQuit(); got != QuitActionQuitNow {
		t.Fatalf("second Ctrl+Q within 1.5s: want QuitActionQuitNow, got %v", got)
	}
	if p.IsArmed() {
		t.Fatal("expected policy disarmed after quit")
	}

	// Press at exact 1.5s boundary quits immediately; press after 1.5s re-arms.
	if got := p.HandleKeyboardQuit(); got != QuitActionHideAndArm {
		t.Fatalf("re-arm Ctrl+Q: want QuitActionHideAndArm, got %v", got)
	}
	now = now.Add(1500 * time.Millisecond)
	if got := p.HandleKeyboardQuit(); got != QuitActionQuitNow {
		t.Fatalf("Ctrl+Q at exact 1.5s boundary: want QuitActionQuitNow, got %v", got)
	}
	if p.IsArmed() {
		t.Fatal("expected boundary quit to clear arm")
	}

	if got := p.HandleKeyboardQuit(); got != QuitActionHideAndArm {
		t.Fatalf("re-arm after boundary quit: want QuitActionHideAndArm, got %v", got)
	}
	now = now.Add(1501 * time.Millisecond)
	if p.IsArmed() {
		t.Fatal("expected policy expired after 1.5s")
	}
	if got := p.HandleKeyboardQuit(); got != QuitActionHideAndArm {
		t.Fatalf("post-expiry Ctrl+Q: want QuitActionHideAndArm, got %v", got)
	}

	// Reset cancels arming (e.g. window reopened).
	p.Reset()
	if p.IsArmed() {
		t.Fatal("expected Reset to clear arm")
	}

	// Menu quit always quits immediately and clears arming.
	if got := p.HandleKeyboardQuit(); got != QuitActionHideAndArm {
		t.Fatalf("arm before menu quit: want QuitActionHideAndArm, got %v", got)
	}
	if got := p.HandleMenuQuit(); got != QuitActionQuitNow {
		t.Fatalf("menu quit: want QuitActionQuitNow, got %v", got)
	}
	if p.IsArmed() {
		t.Fatal("expected menu quit to clear arm")
	}

	// Held/repeated Ctrl+Q without key release MUST NOT trigger a second press or quit.
	if !p.BeginQuitKeyPress() {
		t.Fatal("initial key press must be accepted")
	}
	if got := p.HandleKeyboardQuit(); got != QuitActionHideAndArm {
		t.Fatalf("initial Ctrl+Q press: want QuitActionHideAndArm, got %v", got)
	}
	if p.BeginQuitKeyPress() {
		t.Fatal("auto-repeat Ctrl+Q without key release must be ignored")
	}
	if !p.IsKeyHeld() {
		t.Fatal("expected keyHeld true while Ctrl+Q held")
	}
	// After releasing q (or Ctrl / focus loss), a second press within 1.5s quits immediately.
	p.ReleaseQuitKey()
	if p.IsKeyHeld() {
		t.Fatal("expected keyHeld false after release")
	}
	if !p.BeginQuitKeyPress() {
		t.Fatal("second distinct key press after release must be accepted")
	}
	now = now.Add(400 * time.Millisecond)
	if got := p.HandleKeyboardQuit(); got != QuitActionQuitNow {
		t.Fatalf("second distinct Ctrl+Q press within 1.5s: want QuitActionQuitNow, got %v", got)
	}
}

func TestIsAudioOnlyURI(t *testing.T) {
	if !isAudioOnlyURI("/music/track.flac") || !isAudioOnlyURI("https://cdn.example.com/ep1.mp3?token=1") {
		t.Fatal("expected audio extensions detected as audio-only")
	}
	if isAudioOnlyURI("/videos/movie.mp4") || isAudioOnlyURI("/videos/clip.mkv") || isAudioOnlyURI("") {
		t.Fatal("expected video or empty URI not audio-only")
	}
}

func TestCompareSemver(t *testing.T) {
	cases := []struct {
		cur  string
		lat  string
		want int
	}{
		{"0.1.2-linux", "v0.1.2", 0},
		{"0.1.2-linux", "v0.1.3", -1},
		{"0.1.2", "0.2.0", -1},
		{"0.1.2", "1.0.0", -1},
		{"1.0.0", "0.9.9", 1},
		{"0.2.1", "v0.2.0", 1},
		{"0.1.10", "0.1.9", 1},
		{"v0.1.2+abc", "0.1.2", 0},
		{"bad", "v0.1.3", 0},
		{"0.1.2", "bad", 0},
	}
	for _, tc := range cases {
		if got := CompareSemver(tc.cur, tc.lat); got != tc.want {
			t.Errorf("CompareSemver(%q, %q) = %d, want %d", tc.cur, tc.lat, got, tc.want)
		}
	}
}

func TestIsSafeReleaseURL(t *testing.T) {
	safe := []string{
		"https://github.com/xiaolai/scena/releases/tag/v0.2.0",
		"https://github.com/xiaolai/scena/releases/latest",
	}
	for _, u := range safe {
		if !IsSafeReleaseURL(u) {
			t.Errorf("expected safe release URL: %s", u)
		}
	}
	unsafe := []string{
		"http://github.com/xiaolai/scena/releases/tag/v0.2.0",
		"https://evil.example.com/xiaolai/scena/releases/tag/v0.2.0",
		"https://github.com/other/repo/releases/tag/v0.2.0",
		"https://github.com/xiaolai/scena/releases/../evil",
		"https://user:pass@github.com/xiaolai/scena/releases/tag/v0.2.0",
		"",
	}
	for _, u := range unsafe {
		if IsSafeReleaseURL(u) {
			t.Errorf("expected unsafe release URL rejected: %s", u)
		}
	}
}

func TestCheckLatestRelease(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/newer":
			_, _ = w.Write([]byte(`{"tag_name":"v0.2.0","html_url":"https://github.com/xiaolai/scena/releases/tag/v0.2.0"}`))
		case "/same":
			_, _ = w.Write([]byte(`{"tag_name":"v0.1.2","html_url":"https://github.com/xiaolai/scena/releases/tag/v0.1.2"}`))
		case "/evil":
			_, _ = w.Write([]byte(`{"tag_name":"v9.9.9","html_url":"https://evil.example.com/scena"}`))
		default:
			w.WriteHeader(http.StatusInternalServerError)
		}
	}))
	defer srv.Close()

	info, hasUpdate, err := CheckLatestRelease(context.Background(), "0.1.2-linux", srv.URL+"/newer")
	if err != nil || !hasUpdate || info.TagName != "v0.2.0" {
		t.Fatalf("newer release mismatch: info=%+v hasUpdate=%v err=%v", info, hasUpdate, err)
	}
	_, hasUpdate, err = CheckLatestRelease(context.Background(), "0.1.2-linux", srv.URL+"/same")
	if err != nil || hasUpdate {
		t.Fatalf("same release mismatch: hasUpdate=%v err=%v", hasUpdate, err)
	}
	if _, _, err := CheckLatestRelease(context.Background(), "0.1.2-linux", srv.URL+"/evil"); err == nil {
		t.Fatal("expected unsafe html_url to be rejected")
	}
	if _, _, err := CheckLatestRelease(context.Background(), "0.1.2-linux", srv.URL+"/fail"); err == nil {
		t.Fatal("expected non-200 response to return error")
	}
}

func TestShouldShowUpdateToastInPrefs(t *testing.T) {
	if !shouldShowUpdateToastInPrefs(true, true) {
		t.Fatal("expected toast routed to Preferences when invoked from open Preferences")
	}
	if shouldShowUpdateToastInPrefs(true, false) {
		t.Fatal("expected fallback to main window when Preferences closed before async result")
	}
	if shouldShowUpdateToastInPrefs(false, true) || shouldShowUpdateToastInPrefs(false, false) {
		t.Fatal("expected main window toast when not invoked from Preferences")
	}
}

func TestCompareSemverPrerelease(t *testing.T) {
	if CompareSemver("0.1.4-beta", "0.1.4") != -1 {
		t.Fatal("expected 0.1.4-beta < 0.1.4")
	}
	if CompareSemver("0.1.4", "0.1.4-beta") != 1 {
		t.Fatal("expected 0.1.4 > 0.1.4-beta")
	}
	if CompareSemver("0.1.4-alpha.1", "0.1.4-alpha.2") != -1 {
		t.Fatal("expected 0.1.4-alpha.1 < 0.1.4-alpha.2")
	}
	if CompareSemver("0.1.4-1", "0.1.4-alpha") != -1 {
		t.Fatal("expected numeric prerelease < non-numeric prerelease")
	}
	if CompareSemver("0.1.4+build1", "0.1.4+build2") != 0 {
		t.Fatal("expected build metadata ignored for equality")
	}
}

func TestCheckLatestReleaseConditionalETag304(t *testing.T) {
	var seenIfNoneMatch string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenIfNoneMatch = r.Header.Get("If-None-Match")
		if seenIfNoneMatch == `"v0.2.0-etag"` {
			w.WriteHeader(http.StatusNotModified)
			return
		}
		w.Header().Set("ETag", `"v0.2.0-etag"`)
		_, _ = w.Write([]byte(`{"tag_name":"v0.2.0","html_url":"https://github.com/xiaolai/scena/releases/tag/v0.2.0"}`))
	}))
	defer srv.Close()

	info, etag, notMod, hasUpdate, err := CheckLatestReleaseConditional(context.Background(), "0.1.4-linux", srv.URL, "", nil)
	if err != nil || notMod || !hasUpdate || etag != `"v0.2.0-etag"` || info.TagName != "v0.2.0" {
		t.Fatalf("initial 200 failed: info=%+v etag=%q notMod=%v hasUpdate=%v err=%v", info, etag, notMod, hasUpdate, err)
	}

	info2, etag2, notMod2, hasUpdate2, err := CheckLatestReleaseConditional(context.Background(), "0.1.4-linux", srv.URL, etag, &info)
	if err != nil || !notMod2 || !hasUpdate2 || seenIfNoneMatch != `"v0.2.0-etag"` || etag2 != etag || info2.TagName != "v0.2.0" {
		t.Fatalf("conditional 304 failed: seen=%q info=%+v etag=%q notMod=%v hasUpdate=%v err=%v", seenIfNoneMatch, info2, etag2, notMod2, hasUpdate2, err)
	}

	// Unsafe cached URL must not report update on 304.
	unsafeCached := LatestReleaseInfo{TagName: "v9.9.9", HTMLURL: "https://evil.example/release"}
	_, _, notMod3, hasUpdate3, err := CheckLatestReleaseConditional(context.Background(), "0.1.4-linux", srv.URL, etag, &unsafeCached)
	if err != nil || !notMod3 || hasUpdate3 {
		t.Fatalf("expected unsafe cached URL ignored on 304: notMod=%v hasUpdate=%v err=%v", notMod3, hasUpdate3, err)
	}

	now := time.Unix(1_700_000_000, 0)
	f := false
	if ShouldAutoCheckUpdates(&f, 0, now) {
		t.Fatal("disabled auto update check must return false")
	}
	if ShouldAutoCheckUpdates(nil, now.Add(-1*time.Hour).Unix(), now) {
		t.Fatal("expected check throttled within 24h")
	}
	if !ShouldAutoCheckUpdates(nil, now.Add(-25*time.Hour).Unix(), now) {
		t.Fatal("expected check due after 24h")
	}
}

func TestCEFReuseAction(t *testing.T) {
	if got := cefReuseAction(false, "", "", "", "ch1", "profA", ""); got != "restart" {
		t.Fatalf("no client must restart, got %q", got)
	}
	if got := cefReuseAction(true, "ch1", "profA", "", "ch1", "profA", ""); got != "navigate" {
		t.Fatalf("same channel/profile/wv must navigate, got %q", got)
	}
	if got := cefReuseAction(true, "ch1", "profA", "", "ch2", "profA", ""); got != "switch" {
		t.Fatalf("compatible channel switch must reuse warmly, got %q", got)
	}
	if got := cefReuseAction(true, "ch1", "profA", "", "ch2", "profB", ""); got != "restart" {
		t.Fatalf("different profile must restart, got %q", got)
	}
	if got := cefReuseAction(true, "ch1", "profA", "", "ch2", "profA", "/opt/wv"); got != "restart" {
		t.Fatalf("different Widevine setting must restart, got %q", got)
	}
}
