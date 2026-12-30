package cefclient

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestIPCFrameRoundTripAndNoAmpEscape(t *testing.T) {
	var buf bytes.Buffer
	in := Command{
		Type:         "open",
		ChannelID:    "com.scenaplayer.plugin.youtube",
		StoreUUID:    "12345678-1234-1234-1234-1234567890ab",
		URL:          "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
		AllowedHosts: []string{"youtube.com"},
		Width:        1024,
		Height:       640,
	}
	if err := WriteMessage(&buf, in); err != nil {
		t.Fatalf("WriteMessage: %v", err)
	}
	if strings.Contains(buf.String(), `\u0026`) {
		t.Fatalf("expected raw '&' without HTML escaping, got %q", buf.String())
	}
	var out Command
	if err := ReadMessage(&buf, &out); err != nil {
		t.Fatalf("ReadMessage: %v", err)
	}
	if out.URL != in.URL || out.Width != in.Width || out.ChannelID != in.ChannelID {
		t.Fatalf("mismatch: got %+v want %+v", out, in)
	}
}

func TestWidevineDiscoveryAbsentAndConfigured(t *testing.T) {
	tmp := t.TempDir()
	// Use injected candidate list so host Chrome/Firefox installs never cause false failures.
	st := DiscoverWidevineCDMInDirs([]CandidateDir{
		{Dir: filepath.Join(tmp, "missing"), Source: "User configured"},
		{Dir: filepath.Join(tmp, "empty"), Source: "Scena user directory"},
	})
	if st.Found {
		t.Fatalf("expected absent Widevine CDM for empty dirs, got %+v", st)
	}

	cdmDir := filepath.Join(tmp, "cdm")
	if err := os.MkdirAll(cdmDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cdmDir, "libwidevinecdm.so"), []byte("stub"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(cdmDir, "manifest.json"), []byte(`{"version":"4.10.2891.0"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	found := DiscoverWidevineCDMInDirs([]CandidateDir{{Dir: cdmDir, Source: "User configured"}})
	if !found.Found || found.Version != "4.10.2891.0" || found.Source != "User configured" {
		t.Fatalf("expected configured CDM discovered, got %+v", found)
	}
}

func TestExplicitFalseSerializedOnWire(t *testing.T) {
	var buf bytes.Buffer
	in := Command{
		Type:     "mute",
		Muted:    BoolPtr(false),
		DarkMode: BoolPtr(false),
	}
	if err := WriteMessage(&buf, in); err != nil {
		t.Fatalf("WriteMessage: %v", err)
	}
	wire := buf.String()
	if !strings.Contains(wire, `"muted":false`) {
		t.Fatalf("expected explicit muted:false on wire, got %q", wire)
	}
	if !strings.Contains(wire, `"darkMode":false`) {
		t.Fatalf("expected explicit darkMode:false on wire, got %q", wire)
	}
	var out Command
	if err := ReadMessage(&buf, &out); err != nil {
		t.Fatalf("ReadMessage: %v", err)
	}
	if out.Muted == nil || *out.Muted != false {
		t.Fatalf("expected Muted=false pointer decoded, got %+v", out.Muted)
	}
	if out.DarkMode == nil || *out.DarkMode != false {
		t.Fatalf("expected DarkMode=false pointer decoded, got %+v", out.DarkMode)
	}
}
