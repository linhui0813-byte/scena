package state

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/xiaolai/scena/apps/linux/internal/models"
)

const (
	IMDbSuggestionBaseURL     = "https://v3.sg.media-imdb.com/suggestion"
	MaxIMDbSuggestRespBytes   = 1 * 1024 * 1024
	MaxMatchSearchResults     = 15
	MaxMatchSearchQueryLength = 128
)

// MatchSearchCandidate represents a clickable title search hit from IMDb Suggestions or TMDb.
type MatchSearchCandidate struct {
	Source    string `json:"source"` // "imdb" | "tmdb"
	Title     string `json:"title"`
	Year      *int   `json:"year,omitempty"`
	IMDbID    string `json:"imdbID,omitempty"`
	TMDBID    *int   `json:"tmdbID,omitempty"`
	Kind      string `json:"kind,omitempty"` // "movie" | "tv"
	PosterURL string `json:"posterURL,omitempty"`
	Overview  string `json:"overview,omitempty"`
}

// BuildIMDbSuggestionURL builds a validated HTTPS-only IMDb Suggestion API endpoint URL for query.
func BuildIMDbSuggestionURL(baseURL, query string) (string, error) {
	base := strings.TrimRight(strings.TrimSpace(baseURL), "/")
	if base == "" {
		base = IMDbSuggestionBaseURL
	}
	if ValidatedHTTPSURL(base) == "" {
		return "", errors.New("IMDb suggestion base URL must use https://")
	}
	q := strings.TrimSpace(query)
	if q == "" {
		return "", errors.New("search query must not be empty")
	}
	if len(q) > MaxMatchSearchQueryLength {
		q = q[:MaxMatchSearchQueryLength]
	}
	bucket := "x"
	for _, r := range strings.ToLower(q) {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') {
			bucket = string(r)
			break
		}
	}
	// IMDb v3 suggestion API uses underscores or standard URL escaping in the last path segment.
	encoded := url.PathEscape(strings.ToLower(q))
	return fmt.Sprintf("%s/%s/%s.json", base, bucket, encoded), nil
}

// SearchIMDbSuggestions queries the keyless IMDb v3 suggestion API (HTTPS-only, bounded size/timeout).
func (s *RatingsService) SearchIMDbSuggestions(ctx context.Context, query string) ([]MatchSearchCandidate, error) {
	s.mu.Lock()
	base := s.imdbSuggestBaseURL
	s.mu.Unlock()
	return s.SearchIMDbSuggestionsAt(ctx, base, query)
}

// SearchIMDbSuggestionsAt allows deterministic HTTPS test servers to override the IMDb suggestion base URL.
func (s *RatingsService) SearchIMDbSuggestionsAt(ctx context.Context, baseURL, query string) ([]MatchSearchCandidate, error) {
	endpoint, err := BuildIMDbSuggestionURL(baseURL, query)
	if err != nil {
		return nil, err
	}
	reqCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, endpoint, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", "Scena/1.0 (Linux)")

	resp, err := s.client().Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("IMDb suggestion HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, MaxIMDbSuggestRespBytes+1))
	if err != nil {
		return nil, err
	}
	if len(body) > MaxIMDbSuggestRespBytes {
		return nil, errors.New("IMDb suggestion response exceeded 1 MB limit")
	}
	return ParseIMDbSuggestionJSON(body)
}

// ParseIMDbSuggestionJSON extracts movie/TV title candidates with valid tt* IDs (ignoring nm* person rows).
func ParseIMDbSuggestionJSON(body []byte) ([]MatchSearchCandidate, error) {
	var payload struct {
		D []struct {
			ID  string `json:"id"`
			L   string `json:"l"`
			Q   string `json:"q"`
			QID string `json:"qid"`
			Y   int    `json:"y"`
			S   string `json:"s"`
			I   *struct {
				ImageURL string `json:"imageUrl"`
			} `json:"i"`
		} `json:"d"`
	}
	if err := json.Unmarshal(body, &payload); err != nil {
		return nil, err
	}
	out := make([]MatchSearchCandidate, 0, len(payload.D))
	for _, d := range payload.D {
		id := strings.ToLower(strings.TrimSpace(d.ID))
		if !reIMDbID.MatchString(id) {
			continue
		}
		title := strings.TrimSpace(d.L)
		if title == "" {
			continue
		}
		kind := "movie"
		qid := strings.ToLower(strings.TrimSpace(d.QID))
		q := strings.ToLower(strings.TrimSpace(d.Q))
		if strings.Contains(qid, "tv") || strings.Contains(q, "tv") || strings.Contains(q, "series") {
			kind = "tv"
		}
		var yr *int
		if d.Y >= 1888 && d.Y <= 2200 {
			y := d.Y
			yr = &y
		}
		poster := ""
		if d.I != nil {
			poster = ValidatedHTTPSURL(d.I.ImageURL)
		}
		out = append(out, MatchSearchCandidate{
			Source:    "imdb",
			Title:     title,
			Year:      yr,
			IMDbID:    id,
			Kind:      kind,
			PosterURL: poster,
			Overview:  strings.TrimSpace(d.S),
		})
		if len(out) >= MaxMatchSearchResults {
			break
		}
	}
	return out, nil
}

// SearchTMDBTitles searches TMDb movies or TV series when a TMDb API key is configured.
func (s *RatingsService) SearchTMDBTitles(ctx context.Context, query, kind string) ([]MatchSearchCandidate, error) {
	key := s.EffectiveTMDBKey()
	q := strings.TrimSpace(query)
	if key == "" || q == "" {
		return nil, nil
	}
	mtype := "movie"
	if strings.EqualFold(kind, "tv") || strings.EqualFold(kind, "episode") || strings.EqualFold(kind, "show") {
		mtype = "tv"
	}
	snap := models.Preferences{}
	if s.prefs != nil {
		snap = s.prefs.Snapshot()
	}
	lang := strings.TrimSpace(snap.TMDBLanguage)
	if lang == "" {
		lang = "en-US"
	}
	params := url.Values{}
	params.Set("query", q)
	params.Set("language", lang)
	params.Set("include_adult", "false")
	raw, err := s.tmdbGet(ctx, "/3/search/"+mtype, params, key)
	if err != nil {
		return nil, err
	}
	var resp struct {
		Results []struct {
			ID           int    `json:"id"`
			Title        string `json:"title"`
			Name         string `json:"name"`
			ReleaseDate  string `json:"release_date"`
			FirstAirDate string `json:"first_air_date"`
			PosterPath   string `json:"poster_path"`
			Overview     string `json:"overview"`
		} `json:"results"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return nil, err
	}
	out := make([]MatchSearchCandidate, 0, len(resp.Results))
	for _, r := range resp.Results {
		title := strings.TrimSpace(r.Title)
		if title == "" {
			title = strings.TrimSpace(r.Name)
		}
		if title == "" {
			continue
		}
		dateStr := r.ReleaseDate
		if dateStr == "" {
			dateStr = r.FirstAirDate
		}
		var yr *int
		if len(dateStr) >= 4 {
			if y, err := strconv.Atoi(dateStr[:4]); err == nil && y >= 1888 && y <= 2200 {
				yr = &y
			}
		}
		tid := r.ID
		poster := ""
		if strings.HasPrefix(r.PosterPath, "/") {
			poster = "https://image.tmdb.org/t/p/w500" + r.PosterPath
		}
		out = append(out, MatchSearchCandidate{
			Source:    "tmdb",
			Title:     title,
			Year:      yr,
			TMDBID:    &tid,
			Kind:      mtype,
			PosterURL: poster,
			Overview:  strings.TrimSpace(r.Overview),
		})
		if len(out) >= MaxMatchSearchResults {
			break
		}
	}
	return out, nil
}

// ResolveTMDBIMDbID resolves the canonical IMDb tt* ID for a selected TMDb movie or TV item.
func (s *RatingsService) ResolveTMDBIMDbID(ctx context.Context, tmdbID int, kind string) (string, error) {
	key := s.EffectiveTMDBKey()
	if key == "" || tmdbID <= 0 {
		return "", nil
	}
	mtype := "movie"
	if strings.EqualFold(kind, "tv") || strings.EqualFold(kind, "episode") || strings.EqualFold(kind, "show") {
		mtype = "tv"
	}
	raw, err := s.tmdbGet(ctx, fmt.Sprintf("/3/%s/%d/external_ids", mtype, tmdbID), url.Values{}, key)
	if err != nil {
		return "", err
	}
	var resp struct {
		IMDbID string `json:"imdb_id"`
	}
	if err := json.Unmarshal(raw, &resp); err != nil {
		return "", err
	}
	id := strings.ToLower(strings.TrimSpace(resp.IMDbID))
	if !reIMDbID.MatchString(id) {
		return "", nil
	}
	return id, nil
}

// SearchMatchCandidates queries TMDb (when configured) and IMDb Suggestion API as a keyless fallback.
func (s *RatingsService) SearchMatchCandidates(ctx context.Context, query, kind string) (imdbHits, tmdbHits []MatchSearchCandidate, err error) {
	var tmdbErr, imdbErr error
	if s.EffectiveTMDBKey() != "" {
		tmdbHits, tmdbErr = s.SearchTMDBTitles(ctx, query, kind)
	}
	imdbHits, imdbErr = s.SearchIMDbSuggestions(ctx, query)
	if len(imdbHits) == 0 && len(tmdbHits) == 0 {
		if imdbErr != nil {
			return nil, nil, imdbErr
		}
		if tmdbErr != nil {
			return nil, nil, tmdbErr
		}
	}
	return imdbHits, tmdbHits, nil
}
