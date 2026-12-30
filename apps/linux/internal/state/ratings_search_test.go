package state

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestBuildIMDbSuggestionURLHTTPSOnly(t *testing.T) {
	u, err := BuildIMDbSuggestionURL("", "Arrival")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if u != "https://v3.sg.media-imdb.com/suggestion/a/arrival.json" {
		t.Fatalf("unexpected URL: %s", u)
	}
	if _, err := BuildIMDbSuggestionURL("http://insecure.example/suggestion", "Arrival"); err == nil {
		t.Fatal("expected http:// suggestion base URL rejected")
	}
	if _, err := BuildIMDbSuggestionURL("", "   "); err == nil {
		t.Fatal("expected empty query rejected")
	}
	numURL, err := BuildIMDbSuggestionURL("", "2001 A Space Odyssey")
	if err != nil || !strings.Contains(numURL, "/suggestion/2/") {
		t.Fatalf("expected digit bucket '2', got %q err=%v", numURL, err)
	}
}

func TestParseAndSearchIMDbSuggestions(t *testing.T) {
	payload := `{
		"d": [
			{"id": "nm0000158", "l": "Tom Hanks", "s": "Actor"},
			{"id": "tt2543164", "l": "Arrival", "q": "feature", "qid": "movie", "y": 2016, "s": "Amy Adams, Jeremy Renner", "i": {"imageUrl": "https://m.media-amazon.com/images/arrival.jpg"}},
			{"id": "tt11280740", "l": "Severance", "q": "TV series", "qid": "tvSeries", "y": 2022, "s": "Adam Scott", "i": {"imageUrl": "http://insecure.example/p.jpg"}}
		]
	}`
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(payload))
	}))
	defer srv.Close()

	svc := NewRatingsService(nil, NewPreferencesStore(t.TempDir(), t.TempDir()), "")
	svc.SetHTTPClient(srv.Client())
	svc.imdbSuggestBaseURL = srv.URL

	imdbHits, tmdbHits, err := svc.SearchMatchCandidates(context.Background(), "Arrival", "movie")
	if err != nil {
		t.Fatalf("SearchMatchCandidates failed: %v", err)
	}
	if len(tmdbHits) != 0 {
		t.Fatalf("expected no TMDb hits without key, got %+v", tmdbHits)
	}
	if len(imdbHits) != 2 {
		t.Fatalf("expected 2 valid tt* title hits (nm* skipped), got %+v", imdbHits)
	}
	if imdbHits[0].IMDbID != "tt2543164" || imdbHits[0].Year == nil || *imdbHits[0].Year != 2016 || imdbHits[0].Kind != "movie" {
		t.Fatalf("unexpected first hit: %+v", imdbHits[0])
	}
	if imdbHits[0].PosterURL == "" {
		t.Fatal("expected https poster URL preserved")
	}
	if imdbHits[1].IMDbID != "tt11280740" || imdbHits[1].Kind != "tv" || imdbHits[1].PosterURL != "" {
		t.Fatalf("expected tv hit with http poster stripped, got %+v", imdbHits[1])
	}
}

type stubSecretBackend struct {
	data map[string]string
}

func (s *stubSecretBackend) Available() bool { return true }
func (s *stubSecretBackend) Get(key string) (string, bool, error) {
	v, ok := s.data[key]
	return v, ok, nil
}
func (s *stubSecretBackend) Set(key, val string) error {
	s.data[key] = val
	return nil
}
func (s *stubSecretBackend) Delete(key string) error {
	delete(s.data, key)
	return nil
}

func TestRatingsServiceUsesSecretStore(t *testing.T) {
	prefs := NewPreferencesStore(t.TempDir(), t.TempDir())
	sec := NewSecretStore(prefs, &stubSecretBackend{data: map[string]string{
		SecretKeyTMDBAPIKey: "keyring-tmdb-key",
	}})
	svc := NewRatingsService(nil, prefs, "")
	svc.SetSecretStore(sec)
	if got := svc.EffectiveTMDBKey(); got != "keyring-tmdb-key" {
		t.Fatalf("expected keyring TMDb key, got %q", got)
	}
}
