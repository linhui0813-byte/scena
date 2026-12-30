package state

import (
	"compress/gzip"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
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

func TestPreferencesFreshCLIDisableHonoredAndPreservedAcrossGUISave(t *testing.T) {
	dir := t.TempDir()
	const ytdlpID = "com.scenaplayer.plugin.ytdlp"

	guiPrefs := NewPreferencesStore(dir, dir)
	guiPrefsStale := NewPreferencesStore(dir, dir)
	cliPrefs := NewPreferencesStore(dir, dir)
	if !guiPrefs.IsPluginEnabled(ytdlpID) {
		t.Fatal("expected yt-dlp enabled initially")
	}

	// CLI disables yt-dlp after both GUI stores already initialized in memory.
	if err := cliPrefs.SetPluginEnabled(ytdlpID, false); err != nil {
		t.Fatalf("cli SetPluginEnabled(false): %v", err)
	}
	// GUI store must observe the fresh disk disable without restarting.
	if guiPrefs.IsPluginEnabled(ytdlpID) {
		t.Fatal("expected GUI store to honor fresh CLI yt-dlp disable from disk")
	}

	// A completely stale GUI store saving unrelated prefs (without reading first) must preserve the CLI disable.
	if err := guiPrefsStale.Update(func(p *models.Preferences) {
		p.Volume = 0.5
	}); err != nil {
		t.Fatalf("guiPrefsStale Update: %v", err)
	}
	reloaded := NewPreferencesStore(dir, dir)
	if reloaded.IsPluginEnabled(ytdlpID) {
		t.Fatal("GUI save overwrote CLI yt-dlp disable")
	}
	if reloaded.Snapshot().Volume != 0.5 {
		t.Fatalf("expected Volume=0.5 persisted, got %v", reloaded.Snapshot().Volume)
	}
}

func TestChannelsStateInitialMigrationUnderLockPreservesExistingState(t *testing.T) {
	k := openTestKernel(t)
	dir := t.TempDir()
	prefs := NewPreferencesStore(dir, dir)
	if err := prefs.SetChannelEnabled(NetflixPluginID, false); err != nil {
		t.Fatalf("SetChannelEnabled legacy: %v", err)
	}
	// Simulate another process already having committed channels-state.json with Netflix enabled + pinned.
	existing := NewChannelsStateStore(k, dir, nil, []string{NetflixPluginID})
	if err := existing.SetChannelPinned(NetflixPluginID, true); err != nil {
		t.Fatalf("existing SetChannelPinned: %v", err)
	}
	// Fresh GUI store opening with legacy prefs must not overwrite existing committed state.
	reopened := NewChannelsStateStore(k, dir, prefs, []string{NetflixPluginID})
	if !reopened.IsChannelEnabled(NetflixPluginID) {
		t.Fatal("initial migration overwrote already-committed channels-state.json")
	}
	if !slices.Contains(reopened.Snapshot().PinnedIDs, NetflixPluginID) {
		t.Fatal("expected committed pin preserved on reopen")
	}
}
