package ui

import (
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
