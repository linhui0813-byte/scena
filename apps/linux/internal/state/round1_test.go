package state

import (
	"compress/gzip"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
)

func openTestKernel(t *testing.T) *coreabi.Kernel {
	t.Helper()
	libPath := coreabi.ResolveLibraryPath()
	if libPath == "" {
		t.Skip("libscena_core.so not built")
	}
	k, err := coreabi.Open(libPath, `{"platform":"linux"}`)
	if err != nil {
		t.Fatalf("coreabi.Open: %v", err)
	}
	t.Cleanup(k.Close)
	return k
}

func TestChannelsStateRefusesBuiltInRemoval(t *testing.T) {
	k := openTestKernel(t)
	dir := t.TempDir()
	prefs := NewPreferencesStore(dir, dir)
	cs := NewChannelsStateStore(k, dir, prefs, []string{NetflixPluginID})

	// Seed a disabled setting on Netflix and ensure refusing removal preserves it untouched.
	if err := cs.SetChannelEnabled(NetflixPluginID, false); err != nil {
		t.Fatalf("SetChannelEnabled: %v", err)
	}
	if err := cs.RemoveCustomChannel(NetflixPluginID); err == nil {
		t.Fatal("expected removing built-in Netflix channel to fail closed")
	}
	if err := cs.RemoveCustomChannel("com.scenaplayer.custom.nonexistent"); err == nil {
		t.Fatal("expected removing unknown channel to fail closed")
	}
	if cs.IsChannelEnabled(NetflixPluginID) {
		t.Fatal("built-in channel settings must not be wiped on refused removal")
	}

	// Custom channel can still be added and removed cleanly.
	added, err := cs.AddCustomChannel(coreabi.WebChannelDescriptor{
		ID:           "com.scenaplayer.custom.demo",
		Name:         "Demo",
		HomeURL:      "https://demo.example.com/",
		AllowedHosts: []string{"demo.example.com"},
		Category:     "custom",
	}, []string{NetflixPluginID}, nil, nil)
	if err != nil {
		t.Fatalf("AddCustomChannel: %v", err)
	}
	if err := cs.RemoveCustomChannel(added.ID); err != nil {
		t.Fatalf("RemoveCustomChannel(custom): %v", err)
	}
	if len(cs.Snapshot().CustomChannels) != 0 {
		t.Fatalf("expected custom channel removed, got %+v", cs.Snapshot().CustomChannels)
	}
}

func TestChannelsStateReloadMergePreservesConcurrentCLIWrite(t *testing.T) {
	k := openTestKernel(t)
	dir := t.TempDir()
	prefs := NewPreferencesStore(dir, dir)
	known := []string{NetflixPluginID, "com.scenaplayer.plugin.youtube"}

	guiStore := NewChannelsStateStore(k, dir, prefs, known)
	cliStore := NewChannelsStateStore(k, dir, prefs, known)

	// CLI writes disable on youtube AFTER guiStore was already loaded.
	if err := cliStore.SetChannelEnabled("com.scenaplayer.plugin.youtube", false); err != nil {
		t.Fatalf("cliStore SetChannelEnabled: %v", err)
	}
	// GUI writes pin on netflix — reload-under-flock MUST preserve CLI's disabled youtube!
	if err := guiStore.SetChannelPinned(NetflixPluginID, true); err != nil {
		t.Fatalf("guiStore SetChannelPinned: %v", err)
	}

	reloaded := NewChannelsStateStore(k, dir, prefs, known)
	st := reloaded.Snapshot()
	if !slices.Contains(st.DisabledIDs, "com.scenaplayer.plugin.youtube") {
		t.Fatalf("CLI write lost during GUI mutation: %+v", st)
	}
	if !slices.Contains(st.PinnedIDs, NetflixPluginID) {
		t.Fatalf("GUI write lost during reload-merge: %+v", st)
	}
}

func TestScanLibraryFoldersAppliesFixMatchPinOverride(t *testing.T) {
	k := openTestKernel(t)
	tmp := t.TempDir()

	// Build a minimal gzip IMDb ratings dataset and import via Rust core.
	gzPath := filepath.Join(tmp, "title.ratings.tsv.gz")
	f, err := os.Create(gzPath)
	if err != nil {
		t.Fatal(err)
	}
	gw := gzip.NewWriter(f)
	_, _ = gw.Write([]byte("tconst\taverageRating\tnumVotes\ntt0000001\t5.0\t100\ntt0000002\t8.7\t50000\n"))
	_ = gw.Close()
	_ = f.Close()

	imdbDB := filepath.Join(tmp, "imdb.sqlite")
	if _, err := k.ImportIMDbGzip(gzPath, imdbDB, 1); err != nil {
		t.Fatalf("ImportIMDbGzip: %v", err)
	}

	cacheDB := filepath.Join(tmp, "ratings-cache.sqlite")
	cRes, err := k.OpenRatingsCache(cacheDB)
	if err != nil || cRes.HandleID == nil {
		t.Fatalf("OpenRatingsCache: res=%+v err=%v", cRes, err)
	}
	hid := *cRes.HandleID
	defer k.CloseRatingsCache(hid)

	mediaDir := filepath.Join(tmp, "media")
	_ = os.MkdirAll(mediaDir, 0o755)
	moviePath := filepath.Join(mediaDir, "Sample.2020.mp4")
	_ = os.WriteFile(moviePath, []byte("stub"), 0o644)
	_ = os.WriteFile(filepath.Join(mediaDir, "Sample.2020.nfo"), []byte(`<movie><title>Sample</title><uniqueid type="imdb">tt0000001</uniqueid></movie>`), 0o644)

	pinnedID := "tt0000002"
	if err := k.PutRatingsPin(hid, coreabi.RatingsPin{
		SubjectKey:    "local:" + moviePath,
		IMDbID:        &pinnedID,
		LockedAtEpoch: 1700000000,
	}); err != nil {
		t.Fatalf("PutRatingsPin: %v", err)
	}

	items := ScanLibraryFoldersWithCache(k, []string{mediaDir}, nil, imdbDB, hid)
	if len(items) != 1 {
		t.Fatalf("expected 1 scanned item, got %d", len(items))
	}
	if items[0].IMDbID != "tt0000002" {
		t.Fatalf("expected Fix Match pin to override NFO tt0000001 -> tt0000002, got %q", items[0].IMDbID)
	}
	if items[0].IMDbRating == nil || *items[0].IMDbRating != 8.7 {
		t.Fatalf("expected pinned IMDb rating 8.7, got %+v", items[0].IMDbRating)
	}
}

func TestPreferencesPluginEnableDisablePersists(t *testing.T) {
	dir := t.TempDir()
	store := NewPreferencesStore(dir, dir)
	if !store.IsPluginEnabled("com.scenaplayer.plugin.ytdlp") {
		t.Fatal("expected yt-dlp enabled by default")
	}
	if err := store.SetPluginEnabled("com.scenaplayer.plugin.ytdlp", false); err != nil {
		t.Fatalf("SetPluginEnabled(false): %v", err)
	}
	reloaded := NewPreferencesStore(dir, dir)
	if reloaded.IsPluginEnabled("com.scenaplayer.plugin.ytdlp") {
		t.Fatal("expected yt-dlp disabled after reload")
	}
	if err := reloaded.SetPluginEnabled("com.scenaplayer.plugin.ytdlp", true); err != nil {
		t.Fatalf("SetPluginEnabled(true): %v", err)
	}
	if !reloaded.IsPluginEnabled("com.scenaplayer.plugin.ytdlp") {
		t.Fatal("expected yt-dlp re-enabled")
	}
}
