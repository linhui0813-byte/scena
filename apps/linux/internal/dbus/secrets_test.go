package dbus

import (
	"errors"
	"os"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type fakeSecretBackend struct {
	available bool
	failSet   bool
	failGet   bool
	items     map[string]string
}

func (f *fakeSecretBackend) Available() bool { return f.available }

func (f *fakeSecretBackend) Get(key string) (string, bool, error) {
	if f.failGet {
		return "", false, errors.New("keyring locked")
	}
	v, ok := f.items[key]
	return v, ok, nil
}

func (f *fakeSecretBackend) Set(key, value string) error {
	if f.failSet {
		return errors.New("keyring locked")
	}
	if f.items == nil {
		f.items = map[string]string{}
	}
	f.items[key] = value
	return nil
}

func (f *fakeSecretBackend) Delete(key string) error {
	if f.failSet {
		return errors.New("keyring locked")
	}
	delete(f.items, key)
	return nil
}

func TestSecretItemAttributesScopedToScena(t *testing.T) {
	attrs := secretItemAttributes(state.SecretKeyTMDBAPIKey)
	if attrs["application"] != "com.scenaplayer.app" || attrs["key"] != state.SecretKeyTMDBAPIKey {
		t.Fatalf("unexpected secret item attributes: %+v", attrs)
	}
}

func TestSecretStoreKeyringAndFallbackAndMigration(t *testing.T) {
	cfgDir := t.TempDir()
	dataDir := t.TempDir()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)

	// 1. Unavailable keyring falls back transparently to 0600 preferences.json.
	down := &fakeSecretBackend{available: false}
	store := state.NewSecretStore(prefs, down)
	inKeyring, err := store.Set(state.SecretKeyTMDBAPIKey, "plain-key-1")
	if err != nil || inKeyring {
		t.Fatalf("expected fallback write to preferences.json, inKeyring=%v err=%v", inKeyring, err)
	}
	if got := store.Get(state.SecretKeyTMDBAPIKey); got != "plain-key-1" {
		t.Fatalf("expected fallback read plain-key-1, got %q", got)
	}
	st, err := os.Stat(prefs.Path())
	if err != nil {
		t.Fatalf("preferences.json missing: %v", err)
	}
	if perm := st.Mode().Perm(); perm != 0o600 {
		t.Fatalf("expected 0600 preferences.json mode, got %o", perm)
	}

	// 2. When keyring becomes available, MigrateFromPreferences moves secret and wipes plaintext.
	up := &fakeSecretBackend{available: true, items: map[string]string{}}
	store.SetBackend(up)
	if n := store.MigrateFromPreferences(); n != 1 {
		t.Fatalf("expected 1 secret migrated, got %d", n)
	}
	if up.items[state.SecretKeyTMDBAPIKey] != "plain-key-1" {
		t.Fatalf("expected secret stored in keyring, got %+v", up.items)
	}
	if prefs.Snapshot().TMDBAPIKey != "" {
		t.Fatalf("expected plaintext TMDBAPIKey wiped after migration, got %q", prefs.Snapshot().TMDBAPIKey)
	}
	if got := store.Get(state.SecretKeyTMDBAPIKey); got != "plain-key-1" {
		t.Fatalf("expected keyring read plain-key-1, got %q", got)
	}

	// 3. Locked/failing keyring Set falls back to 0600 preferences.json cleanly.
	up.failSet = true
	inKeyring, err = store.Set(state.SecretKeyDoubanToken, "tok-fallback")
	if err != nil || inKeyring {
		t.Fatalf("expected fallback on locked keyring Set, inKeyring=%v err=%v", inKeyring, err)
	}
	if got := prefs.Snapshot().DoubanToken; got != "tok-fallback" {
		t.Fatalf("expected fallback DoubanToken persisted, got %q", got)
	}
	up.failGet = true
	if got := store.Get(state.SecretKeyDoubanToken); got != "tok-fallback" {
		t.Fatalf("expected fallback Get when keyring read fails, got %q", got)
	}

	// 4. Nil/closed FreeDesktopSecrets is safe.
	var nilSvc *FreeDesktopSecrets
	if nilSvc.Available() {
		t.Fatal("expected nil FreeDesktopSecrets unavailable")
	}
	if _, _, err := nilSvc.Get("k"); err != nil {
		t.Fatalf("unexpected nil Get error: %v", err)
	}
	nilSvc.Close()

	// 5. Clearing a secret removes it from keyring and preferences.
	up.failSet = false
	up.failGet = false
	_ = prefs.Update(func(p *models.Preferences) { p.TMDBAPIKey = "stale" })
	if inKeyring, err := store.Set(state.SecretKeyTMDBAPIKey, ""); err != nil || !inKeyring {
		t.Fatalf("expected keyring delete success, inKeyring=%v err=%v", inKeyring, err)
	}
	if _, exists := up.items[state.SecretKeyTMDBAPIKey]; exists {
		t.Fatal("expected keyring item deleted")
	}
	if prefs.Snapshot().TMDBAPIKey != "" {
		t.Fatal("expected preferences plaintext cleared on delete")
	}
}
