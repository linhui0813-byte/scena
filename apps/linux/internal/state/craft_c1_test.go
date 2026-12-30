package state

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
)

func TestWatchHistoryPreservesIMDbRatingAcrossRemoveAndReload(t *testing.T) {
	k, err := coreabi.Open("", `{"platform":"linux"}`)
	if err != nil {
		t.Fatalf("coreabi.Open failed: %v", err)
	}
	defer k.Close()

	dir := t.TempDir()
	histPath := filepath.Join(dir, "watch-history.json")
	store := NewWatchHistoryStore(k, histPath)

	r1, r2 := 8.4, 7.9
	if err := store.Record(coreabi.WatchHistoryEntry{
		ID:             "file:/media/movie-a.mkv",
		SourcePluginID: "com.scenaplayer.plugin.library",
		SourceKind:     "local",
		Title:          "Movie A",
		ResumeTarget:   "/media/movie-a.mkv",
		IMDbRating:     &r1,
	}); err != nil {
		t.Fatalf("Record movie A: %v", err)
	}
	if err := store.Record(coreabi.WatchHistoryEntry{
		ID:             "file:/media/movie-b.mkv",
		SourcePluginID: "com.scenaplayer.plugin.library",
		SourceKind:     "local",
		Title:          "Movie B",
		ResumeTarget:   "/media/movie-b.mkv",
		IMDbRating:     &r2,
	}); err != nil {
		t.Fatalf("Record movie B: %v", err)
	}

	// Remove Movie B; Rust core save_atomic drops imdbRating from watch-history.json,
	// so the atomic sidecar must preserve Movie A's rating and prune Movie B's.
	if err := store.Remove("file:/media/movie-b.mkv"); err != nil {
		t.Fatalf("Remove movie B: %v", err)
	}

	reloaded := NewWatchHistoryStore(k, histPath)
	entries := reloaded.Entries()
	if len(entries) != 1 {
		t.Fatalf("expected 1 surviving entry, got %d", len(entries))
	}
	if entries[0].ID != "file:/media/movie-a.mkv" {
		t.Fatalf("unexpected surviving entry ID: %s", entries[0].ID)
	}
	if entries[0].IMDbRating == nil || *entries[0].IMDbRating != r1 {
		t.Fatalf("expected surviving entry IMDbRating=%.1f after save+reload, got %v", r1, entries[0].IMDbRating)
	}

	// Sidecar must be 0600 permissions and contain only Movie A.
	sidecarPath := histPath + ".ratings.json"
	st, err := os.Stat(sidecarPath)
	if err != nil {
		t.Fatalf("expected ratings sidecar at %s: %v", sidecarPath, err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Fatalf("expected sidecar mode 0600, got %o", st.Mode().Perm())
	}

	// Clearing history removes the sidecar cleanly.
	if err := reloaded.Clear(); err != nil {
		t.Fatalf("Clear: %v", err)
	}
	if _, err := os.Stat(sidecarPath); !os.IsNotExist(err) {
		t.Fatalf("expected sidecar deleted after Clear, stat err=%v", err)
	}
}

func TestScanLibraryMixedEpisodeNFOSharesLocalizedTVShowTitle(t *testing.T) {
	k, err := coreabi.Open("", `{"platform":"linux"}`)
	if err != nil {
		t.Fatalf("coreabi.Open failed: %v", err)
	}
	defer k.Close()

	root := t.TempDir()
	showDir := filepath.Join(root, "Andor")
	if err := os.MkdirAll(showDir, 0o700); err != nil {
		t.Fatal(err)
	}
	// Shared localized tvshow.nfo in show folder.
	tvNFO := `<tvshow><title>安多</title><year>2022</year></tvshow>`
	if err := os.WriteFile(filepath.Join(showDir, "tvshow.nfo"), []byte(tvNFO), 0o600); err != nil {
		t.Fatal(err)
	}
	// Episode A has its own episode-level .nfo overwriting Title.
	epA := filepath.Join(showDir, "Andor.S01E01.1080p.mkv")
	if err := os.WriteFile(epA, []byte("a"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(showDir, "Andor.S01E01.1080p.nfo"), []byte(`<episodedetails><title>Kassa</title></episodedetails>`), 0o600); err != nil {
		t.Fatal(err)
	}
	// Episode B has NO episode-level .nfo.
	epB := filepath.Join(showDir, "Andor.S01E02.1080p.mkv")
	if err := os.WriteFile(epB, []byte("b"), 0o600); err != nil {
		t.Fatal(err)
	}

	items := ScanLibraryFolders(k, []string{showDir}, nil, "")
	if len(items) != 2 {
		t.Fatalf("expected 2 episodes, got %d", len(items))
	}
	for _, it := range items {
		if it.ShowTitle != "安多" {
			t.Fatalf("expected ShowTitle='安多' for %s (mixed NFO coverage), got %q (Title=%q)", filepath.Base(it.Path), it.ShowTitle, it.Title)
		}
	}
}
