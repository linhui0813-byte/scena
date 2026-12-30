package state

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
)

func TestParseMediaIdentityJSONLDMovieAndTVEpisode(t *testing.T) {
	ch := models.ChannelInfo{
		Slug:     "netflix",
		Category: "international",
		Section:  models.SectionWatching,
		Descriptor: coreabi.WebChannelDescriptor{
			ID:              NetflixPluginID,
			Name:            "Netflix",
			HistoryPatterns: []string{"/watch/"},
		},
	}

	moviePayload := `{
		"href": "https://www.netflix.com/watch/812345",
		"jsonLDBlocks": ["{\"@type\":\"Movie\",\"name\":\"Arrival (2016) - Netflix\",\"datePublished\":\"2016-11-11\",\"sameAs\":[\"https://www.imdb.com/title/tt2543164/\",\"https://movie.douban.com/subject/21324900/\"]}"],
		"domWatchProviders": [
			{"name":"Netflix","offer":"subscription","href":"https://www.netflix.com/watch/812345"},
			{"name":"Add to Watchlist","offer":"free","href":"https://www.imdb.com/watchlist"}
		]
	}`
	got := ParseMediaIdentityJSON(moviePayload, ch, "https://www.netflix.com/watch/812345")
	if got == nil {
		t.Fatal("expected movie identity, got nil")
	}
	if got.Kind != "movie" || got.Title != "Arrival" || got.Year == nil || *got.Year != 2016 {
		t.Fatalf("unexpected movie identity: %+v", got)
	}
	if got.IMDbID != "tt2543164" || got.DoubanID != "21324900" {
		t.Fatalf("unexpected external IDs: imdb=%q douban=%q", got.IMDbID, got.DoubanID)
	}
	if len(got.WatchProviders) != 1 || got.WatchProviders[0].Name != "Netflix" {
		t.Fatalf("expected denied watchlist provider filtered out, got %+v", got.WatchProviders)
	}

	tvPayload := `{
		"href": "https://www.imdb.com/title/tt11280740/",
		"jsonLDBlocks": ["{\"@type\":\"TVEpisode\",\"name\":\"Good News About Hell\",\"partOfSeries\":{\"@type\":\"TVSeries\",\"name\":\"Severance\",\"startDate\":\"2022\",\"sameAs\":\"https://www.imdb.com/title/tt11280740/\"}}"]
	}`
	tvGot := ParseMediaIdentityJSON(tvPayload, ch, "https://www.imdb.com/title/tt11280740/")
	if tvGot == nil || tvGot.Kind != "tv" || tvGot.Title != "Severance" || tvGot.Year == nil || *tvGot.Year != 2022 {
		t.Fatalf("unexpected tv identity: %+v", tvGot)
	}
}

func TestParseMediaIdentityRejectsBrowseAndMusic(t *testing.T) {
	ch := models.ChannelInfo{
		Slug:     "netflix",
		Category: "international",
		Section:  models.SectionWatching,
		Descriptor: coreabi.WebChannelDescriptor{
			ID:              NetflixPluginID,
			Name:            "Netflix",
			HistoryPatterns: []string{"/watch/"},
		},
	}
	browse := `{"href":"https://www.netflix.com/browse","ogTitle":"Home - Netflix","documentTitle":"Home - Netflix"}`
	if got := ParseMediaIdentityJSON(browse, ch, "https://www.netflix.com/browse"); got != nil {
		t.Fatalf("expected browse page rejected, got %+v", got)
	}
	music := ch
	music.Section = models.SectionListening
	if got := ParseMediaIdentityJSON(`{"href":"https://www.netflix.com/watch/1","jsonLDBlocks":["{\"@type\":\"Movie\",\"name\":\"X\"}"]}`, music, "https://www.netflix.com/watch/1"); got != nil {
		t.Fatalf("expected listening channel rejected, got %+v", got)
	}
}

func TestShouldWeeklyRefreshIMDb(t *testing.T) {
	now := time.Unix(1_700_000_000, 0)
	if ShouldWeeklyRefreshIMDb(false, 0, now) {
		t.Fatal("should not refresh when disabled")
	}
	if !ShouldWeeklyRefreshIMDb(true, 0, now) {
		t.Fatal("should refresh when never synced")
	}
	if ShouldWeeklyRefreshIMDb(true, now.Add(-6*24*time.Hour).Unix(), now) {
		t.Fatal("should not refresh before 7 days")
	}
	if !ShouldWeeklyRefreshIMDb(true, now.Add(-8*24*time.Hour).Unix(), now) {
		t.Fatal("should refresh after 7 days")
	}
}

func TestMatchProviderToChannelAndAvailableOn(t *testing.T) {
	cat := &ChannelCatalog{
		Channels: []models.ChannelInfo{
			{Slug: "netflix", Section: models.SectionWatching, Descriptor: buildNetflixDescriptor()},
			{Slug: "primevideo", Section: models.SectionWatching, Descriptor: buildPrimeVideoDescriptor()},
		},
	}
	sym, slug, _, ok := MatchProviderToChannel("Amazon Prime Video", cat, func(string) bool { return true })
	if sym != "primevideo" || slug != "primevideo" || !ok {
		t.Fatalf("expected primevideo route, got sym=%q slug=%q ok=%v", sym, slug, ok)
	}
	_, _, _, hidden := MatchProviderToChannel("Netflix", cat, func(string) bool { return false })
	if hidden {
		t.Fatal("hidden/disabled channel must NOT report opensInScena=true")
	}
	merged := BuildAvailableOnProviders(
		"/media/arrival.mkv",
		[]AvailableOnProvider{{Name: "Netflix", Offer: "subscription", SymbolSlug: "netflix", ChannelSlug: "netflix", OpensInScena: true}},
		[]WebChannelWatchProvider{
			{Name: "Netflix", Offer: "subscription", Href: "https://www.netflix.com/title/1"},
			{Name: "Hulu", Offer: "subscription", Href: "https://www.hulu.com/movie/1"},
		},
		cat,
		func(string) bool { return true },
	)
	if len(merged) != 3 {
		t.Fatalf("expected 3 deduplicated providers (local, netflix, hulu), got %+v", merged)
	}
	if merged[0].Offer != "local" || merged[1].Name != "Netflix" || merged[2].Name != "Hulu" {
		t.Fatalf("unexpected provider order: %+v", merged)
	}
}

func TestDoubanCircuitBreakerTripsOnCaptcha(t *testing.T) {
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("<html><title>登录</title>sec.douban.com captcha</html>"))
	}))
	defer srv.Close()

	cfgDir := t.TempDir()
	dataDir := t.TempDir()
	prefs := NewPreferencesStore(cfgDir, dataDir)
	_ = prefs.Update(func(p *models.Preferences) {
		p.DoubanEnabled = true
		p.DoubanEndpoint = srv.URL + "/j/subject_suggest"
	})
	svc := NewRatingsService(nil, prefs, "")
	svc.SetHTTPClient(srv.Client())

	_, _, _, blocked, searchURL := svc.LookupDouban(context.Background(), "Arrival", "", nil)
	if !blocked {
		t.Fatal("expected Douban CAPTCHA page to trip circuit breaker")
	}
	if !strings.Contains(searchURL, "search.douban.com") {
		t.Fatalf("expected guaranteed search.douban.com fallback, got %q", searchURL)
	}
	if until := prefs.Snapshot().DoubanBreakerUntilUnix; until <= time.Now().Add(5*time.Hour).Unix() {
		t.Fatalf("expected 6h circuit breaker persisted, got until=%d", until)
	}
}
