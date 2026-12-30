package ui

import (
	"bytes"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
)

func captureStdout(t *testing.T, fn func()) string {
	t.Helper()
	old := os.Stdout
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	os.Stdout = w
	fn()
	_ = w.Close()
	os.Stdout = old
	var buf bytes.Buffer
	_, _ = io.Copy(&buf, r)
	_ = r.Close()
	return buf.String()
}

func TestHeadlessCLIParityCommands(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("XDG_CONFIG_HOME", tmp)
	t.Setenv("XDG_DATA_HOME", tmp)

	// Missing arguments return exit 2.
	captureStdout(t, func() {
		if handled, code := HandleHeadlessCLI([]string{"--ratings", "--json"}); !handled || code != 2 {
			t.Fatalf("expected --ratings missing arg exit 2, got handled=%v code=%d", handled, code)
		}
		if handled, code := HandleHeadlessCLI([]string{"--library-scan", "--json"}); !handled || code != 2 {
			t.Fatalf("expected --library-scan missing arg exit 2, got handled=%v code=%d", handled, code)
		}
		if handled, code := HandleHeadlessCLI([]string{"--add-channel", "OnlyName", "--json"}); !handled || code != 2 {
			t.Fatalf("expected --add-channel missing url exit 2, got handled=%v code=%d", handled, code)
		}

		// Non-HTTPS URL rejected for --add-channel.
		if handled, code := HandleHeadlessCLI([]string{"--add-channel", "Demo", "http://example.com", "--json"}); !handled || code != 1 {
			t.Fatalf("expected http:// rejected by --add-channel, got handled=%v code=%d", handled, code)
		}

		// Non-existent dir rejected for --library-scan.
		if handled, code := HandleHeadlessCLI([]string{"--library-scan", filepath.Join(tmp, "missing"), "--json"}); !handled || code != 1 {
			t.Fatalf("expected missing dir rejected, got handled=%v code=%d", handled, code)
		}
	})

	// --library-scan finds synthetic local media file and returns JSON.
	mediaDir := filepath.Join(tmp, "media")
	if err := os.MkdirAll(mediaDir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(mediaDir, "Arrival.2016.mp4"), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	var scanCode int
	scanOut := captureStdout(t, func() {
		_, scanCode = HandleHeadlessCLI([]string{"--library-scan", mediaDir, "--json"})
	})
	if scanCode != 0 {
		t.Fatalf("--library-scan failed with code %d: %s", scanCode, scanOut)
	}
	var scanDoc struct {
		OK    bool `json:"ok"`
		Count int  `json:"count"`
	}
	if err := json.Unmarshal([]byte(scanOut), &scanDoc); err != nil || !scanDoc.OK || scanDoc.Count != 1 {
		t.Fatalf("unexpected --library-scan JSON: %s (err=%v)", scanOut, err)
	}

	// --podcasts-list reads persisted podcasts.json cleanly.
	scenaDir := filepath.Join(tmp, "scena")
	if err := os.MkdirAll(scenaDir, 0o700); err != nil {
		t.Fatal(err)
	}
	podDoc := models.PodcastStoreDocument{
		SchemaVersion: 1,
		Shows: []coreabi.PodcastShow{
			{ID: "p1", Title: "Demo Pod", Author: "Host", FeedURL: "https://example.com/feed.xml"},
		},
	}
	raw, _ := json.Marshal(podDoc)
	if err := os.WriteFile(filepath.Join(scenaDir, "podcasts.json"), raw, 0o600); err != nil {
		t.Fatal(err)
	}
	var podCode int
	podOut := captureStdout(t, func() {
		_, podCode = HandleHeadlessCLI([]string{"--podcasts-list", "--json"})
	})
	if podCode != 0 {
		t.Fatalf("--podcasts-list failed with code %d: %s", podCode, podOut)
	}
	var podResp struct {
		OK    bool `json:"ok"`
		Count int  `json:"count"`
	}
	if err := json.Unmarshal([]byte(podOut), &podResp); err != nil || !podResp.OK || podResp.Count != 1 {
		t.Fatalf("unexpected --podcasts-list JSON: %s (err=%v)", podOut, err)
	}

	// --add-channel succeeds when Rust core is available (SCENA_CORE_SO).
	if os.Getenv("SCENA_CORE_SO") != "" {
		var addCode int
		addOut := captureStdout(t, func() {
			_, addCode = HandleHeadlessCLI([]string{"--add-channel", "Example TV", "https://example.org/watch", "--json"})
		})
		if addCode != 0 {
			t.Fatalf("--add-channel failed with code %d: %s", addCode, addOut)
		}
		var addResp struct {
			OK bool `json:"ok"`
		}
		if err := json.Unmarshal([]byte(addOut), &addResp); err != nil || !addResp.OK {
			t.Fatalf("unexpected --add-channel JSON: %s (err=%v)", addOut, err)
		}
	}
}
