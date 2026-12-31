package state

import (
	"encoding/json"
	"os"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
)

// WatchHistoryStore wraps Rust core watch_history.load / save_atomic with a mutex and fail-closed corrupt state.
type WatchHistoryStore struct {
	mu      sync.Mutex
	kernel  *coreabi.Kernel
	path    string
	doc     coreabi.WatchHistoryDocument
	corrupt string
}

func NewWatchHistoryStore(kernel *coreabi.Kernel, filePath string) *WatchHistoryStore {
	s := &WatchHistoryStore{
		kernel: kernel,
		path:   filePath,
		doc: coreabi.WatchHistoryDocument{
			SchemaVersion:     1,
			HiddenFolderPaths: []string{},
			Entries:           []coreabi.WatchHistoryEntry{},
		},
	}
	s.Reload()
	return s
}

func (s *WatchHistoryStore) Reload() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.kernel == nil {
		return
	}
	res, err := s.kernel.LoadWatchHistory(s.path, 200)
	if err != nil {
		s.corrupt = err.Error()
		s.doc.IsHistoryPaused = true
		return
	}
	s.doc = res.Document
	if s.doc.Entries == nil {
		s.doc.Entries = []coreabi.WatchHistoryEntry{}
	}
	if s.doc.HiddenFolderPaths == nil {
		s.doc.HiddenFolderPaths = []string{}
	}
	if res.Corrupt {
		msg := "Watch history was corrupt and paused (fail-closed)."
		if res.Error != nil {
			msg = *res.Error
		}
		s.corrupt = msg
	} else {
		s.corrupt = ""
		// Restore optional UI-display imdbRating fields not serialized by Rust core:
		// read legacy inline values from watch-history.json, overlaid with the atomic sidecar.
		ratings := map[string]float64{}
		if raw, rErr := os.ReadFile(s.path); rErr == nil {
			var doc struct {
				Entries []struct {
					ID         string   `json:"id"`
					IMDbRating *float64 `json:"imdbRating"`
				} `json:"entries"`
			}
			if json.Unmarshal(raw, &doc) == nil {
				for _, e := range doc.Entries {
					if e.ID != "" && e.IMDbRating != nil && *e.IMDbRating > 0 {
						ratings[e.ID] = *e.IMDbRating
					}
				}
			}
		}
		if sideRaw, sErr := os.ReadFile(s.ratingsSidecarPath()); sErr == nil {
			var sidecar map[string]float64
			if json.Unmarshal(sideRaw, &sidecar) == nil {
				for id, val := range sidecar {
					if id != "" && val > 0 {
						ratings[id] = val
					}
				}
			}
		}
		for i := range s.doc.Entries {
			if s.doc.Entries[i].IMDbRating == nil {
				if r, ok := ratings[s.doc.Entries[i].ID]; ok {
					rv := r
					s.doc.Entries[i].IMDbRating = &rv
				}
			}
		}
	}
}

func (s *WatchHistoryStore) ratingsSidecarPath() string {
	return s.path + ".ratings.json"
}

func (s *WatchHistoryStore) CorruptError() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.corrupt
}

func (s *WatchHistoryStore) Entries() []coreabi.WatchHistoryEntry {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.doc.Entries)
}

func (s *WatchHistoryStore) IsPaused() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.doc.IsHistoryPaused
}

func (s *WatchHistoryStore) SetPaused(paused bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.doc.IsHistoryPaused = paused
	return s.saveLocked()
}

func (s *WatchHistoryStore) HiddenFolderPaths() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Clone(s.doc.HiddenFolderPaths)
}

func (s *WatchHistoryStore) AddHiddenFolder(folder string) error {
	folder = strings.TrimSpace(folder)
	if folder == "" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if !slices.Contains(s.doc.HiddenFolderPaths, folder) {
		s.doc.HiddenFolderPaths = append(s.doc.HiddenFolderPaths, folder)
	}
	return s.saveLocked()
}

func (s *WatchHistoryStore) RemoveHiddenFolder(folder string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.doc.HiddenFolderPaths = slices.DeleteFunc(s.doc.HiddenFolderPaths, func(f string) bool {
		return f == folder
	})
	return s.saveLocked()
}

func (s *WatchHistoryStore) Clear() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.doc.Entries = []coreabi.WatchHistoryEntry{}
	return s.saveLocked()
}

// CanonicalID delegates to Rust core watch_history.canonical_entry_id when available.
func (s *WatchHistoryStore) CanonicalID(kind, path, url, pluginID, contentID string) string {
	if s.kernel != nil {
		if id, err := s.kernel.CanonicalEntryID(kind, path, url, pluginID, contentID); err == nil && id != "" {
			return id
		}
	}
	switch kind {
	case "local":
		return "file:" + path
	case "url":
		return "url:" + url
	case "channel":
		return "channel:" + strings.TrimSpace(pluginID) + ":" + strings.TrimSpace(contentID)
	default:
		return kind + ":" + url + path
	}
}

// UpdateProgress updates position/duration/timestamp without incrementing PlayCount (P1-10).
func (s *WatchHistoryStore) UpdateProgress(id string, posSec, durSec float64, completed bool) error {
	if id == "" {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.doc.IsHistoryPaused || s.corrupt != "" {
		return nil
	}
	idx := slices.IndexFunc(s.doc.Entries, func(e coreabi.WatchHistoryEntry) bool {
		return e.ID == id
	})
	if idx < 0 {
		return nil
	}
	e := s.doc.Entries[idx]
	if posSec >= 0 {
		p := posSec
		e.PositionSeconds = &p
	}
	if durSec > 0 {
		d := durSec
		e.DurationSeconds = &d
	}
	e.IsCompleted = completed
	e.LastWatchedAt = time.Now().UTC().Format(time.RFC3339)
	s.doc.Entries[idx] = e
	return s.saveLocked()
}

func (s *WatchHistoryStore) Record(entry coreabi.WatchHistoryEntry) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.doc.IsHistoryPaused || s.corrupt != "" {
		return nil
	}
	if entry.ID == "" {
		return nil
	}
	if entry.LastWatchedAt == "" {
		entry.LastWatchedAt = time.Now().UTC().Format(time.RFC3339)
	}
	if entry.PlayCount < 1 {
		entry.PlayCount = 1
	}
	idx := slices.IndexFunc(s.doc.Entries, func(e coreabi.WatchHistoryEntry) bool {
		return e.ID == entry.ID
	})
	if idx >= 0 {
		existing := s.doc.Entries[idx]
		entry.PlayCount = existing.PlayCount + 1
		if s.kernel != nil {
			exArt, exProv, exAsp := derefStr(existing.ArtworkPathOrURL), derefStr(existing.CoverProvenance), derefStr(existing.CoverAspect)
			inArt, inProv, inAsp := derefStr(entry.ArtworkPathOrURL), derefStr(entry.CoverProvenance), derefStr(entry.CoverAspect)
			exRank, exErr := s.kernel.ProvenanceRank(exProv, exArt, false)
			inRank, inErr := s.kernel.ProvenanceRank(inProv, inArt, true)
			if exArt == "" || exErr != nil || inErr != nil || exRank == 0 || inRank >= exRank {
				if merged, err := s.kernel.MergeCover(exArt, exProv, exAsp, inArt, inProv, inAsp); err == nil {
					entry.ArtworkPathOrURL = merged.ArtworkPathOrURL
					entry.CoverProvenance = merged.CoverProvenance
					entry.CoverAspect = merged.CoverAspect
				}
			} else {
				entry.ArtworkPathOrURL = existing.ArtworkPathOrURL
				entry.CoverProvenance = existing.CoverProvenance
				entry.CoverAspect = existing.CoverAspect
			}
		} else if entry.ArtworkPathOrURL == nil {
			entry.ArtworkPathOrURL = existing.ArtworkPathOrURL
		}
		if entry.IMDbRating == nil {
			entry.IMDbRating = existing.IMDbRating
		}
		s.doc.Entries = slices.Delete(s.doc.Entries, idx, idx+1)
	}
	s.doc.Entries = append([]coreabi.WatchHistoryEntry{entry}, s.doc.Entries...)
	if len(s.doc.Entries) > 200 {
		s.doc.Entries = s.doc.Entries[:200]
	}
	return s.saveLocked()
}

func (s *WatchHistoryStore) Remove(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.doc.Entries = slices.DeleteFunc(s.doc.Entries, func(e coreabi.WatchHistoryEntry) bool {
		return e.ID == id
	})
	return s.saveLocked()
}

func (s *WatchHistoryStore) SeedDemoIfEmpty() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.doc.Entries) > 0 || s.corrupt != "" {
		return
	}
	strPtr := func(v string) *string { return &v }
	f64Ptr := func(v float64) *float64 { return &v }
	now := time.Now().UTC()
	s.doc.Entries = []coreabi.WatchHistoryEntry{
		{
			ID:              "demo:blade-runner-2049",
			SourcePluginID:  "com.scenaplayer.plugin.library",
			SourceKind:      "local",
			Title:           "Blade Runner 2049",
			Subtitle:        strPtr("2017 · 4K HDR · Local"),
			ResumeTarget:    "demo://blade-runner-2049",
			CoverAspect:     strPtr("poster"),
			CoverProvenance: strPtr("catalog_enrich"),
			PositionSeconds: f64Ptr(4320),
			DurationSeconds: f64Ptr(9840),
			LastWatchedAt:   now.Add(-25 * time.Minute).Format(time.RFC3339),
			PlayCount:       2,
			IMDbRating:      f64Ptr(8.0),
		},
		{
			ID:              "demo:arrival",
			SourcePluginID:  NetflixPluginID,
			SourceKind:      "webChannel",
			Title:           "Arrival",
			Subtitle:        strPtr("2016 · Netflix"),
			ResumeTarget:    "https://www.netflix.com/browse",
			CoverAspect:     strPtr("poster"),
			CoverProvenance: strPtr("og_image"),
			PositionSeconds: f64Ptr(2100),
			DurationSeconds: f64Ptr(6960),
			LastWatchedAt:   now.Add(-3 * time.Hour).Format(time.RFC3339),
			PlayCount:       1,
			IMDbRating:      f64Ptr(7.9),
		},
		{
			ID:              "demo:blender-big-buck",
			SourcePluginID:  "com.scenaplayer.plugin.youtube",
			SourceKind:      "webChannel",
			Title:           "Spring — Blender Open Movie",
			Subtitle:        strPtr("Short Film · YouTube"),
			ResumeTarget:    "https://www.youtube.com/watch?v=WhWc3b3KhnY",
			CoverAspect:     strPtr("landscape"),
			CoverProvenance: strPtr("url_template"),
			PositionSeconds: f64Ptr(180),
			DurationSeconds: f64Ptr(464),
			LastWatchedAt:   now.Add(-6 * time.Hour).Format(time.RFC3339),
			PlayCount:       3,
			IMDbRating:      f64Ptr(7.6),
		},
		{
			ID:              "demo:syntax-podcast",
			SourcePluginID:  "com.scenaplayer.plugin.podcasts",
			SourceKind:      "url",
			Title:           "Cinema Sound Design Deep Dive",
			Subtitle:        strPtr("Podcast · 48 min"),
			ResumeTarget:    "https://example.com/podcast-ep1.mp3",
			CoverAspect:     strPtr("square"),
			CoverProvenance: strPtr("media_session"),
			PositionSeconds: f64Ptr(1220),
			DurationSeconds: f64Ptr(2880),
			LastWatchedAt:   now.Add(-14 * time.Hour).Format(time.RFC3339),
			PlayCount:       1,
		},
		{
			ID:              "demo:solaris",
			SourcePluginID:  PrimeVideoPluginID,
			SourceKind:      "webChannel",
			Title:           "Dune: Part Two",
			Subtitle:        strPtr("2024 · Prime Video"),
			ResumeTarget:    "https://www.primevideo.com/",
			CoverAspect:     strPtr("poster"),
			CoverProvenance: strPtr("json_ld"),
			PositionSeconds: f64Ptr(5820),
			DurationSeconds: f64Ptr(9960),
			LastWatchedAt:   now.Add(-26 * time.Hour).Format(time.RFC3339),
			PlayCount:       1,
			IMDbRating:      f64Ptr(8.5),
		},
		{
			ID:              "demo:dune-score",
			SourcePluginID:  "com.scenaplayer.plugin.spotify",
			SourceKind:      "webChannel",
			Title:           "Film Score Classics",
			Subtitle:        strPtr("Spotify · Playlist"),
			ResumeTarget:    "https://open.spotify.com/",
			CoverAspect:     strPtr("square"),
			CoverProvenance: strPtr("media_session"),
			LastWatchedAt:   now.Add(-48 * time.Hour).Format(time.RFC3339),
			PlayCount:       4,
		},
	}
}

func (s *WatchHistoryStore) saveLocked() error {
	var err error
	if s.kernel == nil {
		err = writeJSONAtomic(s.path, s.doc)
	} else {
		err = s.kernel.SaveWatchHistoryAtomic(s.path, s.doc)
	}
	if err != nil {
		return err
	}
	// Persist surviving non-zero imdbRating values in an atomic 0600 sidecar so Rust core
	// round-trips never drop display ratings after deleting/updating an entry.
	ratings := make(map[string]float64, len(s.doc.Entries))
	for _, e := range s.doc.Entries {
		if e.ID != "" && e.IMDbRating != nil && *e.IMDbRating > 0 {
			ratings[e.ID] = *e.IMDbRating
		}
	}
	if len(ratings) == 0 {
		if rmErr := os.Remove(s.ratingsSidecarPath()); rmErr != nil && !os.IsNotExist(rmErr) {
			return rmErr
		}
		return nil
	}
	return writeJSONAtomic(s.ratingsSidecarPath(), ratings)
}

func derefStr(p *string) string {
	if p == nil {
		return ""
	}
	return *p
}

// EntryCategory classifies a watch history item for Recently Enjoyed filter chips.
func EntryCategory(e coreabi.WatchHistoryEntry) string {
	id := strings.ToLower(e.SourcePluginID)
	if strings.Contains(id, "podcast") || strings.Contains(id, "spotify") || strings.Contains(id, "music") || strings.Contains(id, "audible") || strings.Contains(id, "soundcloud") || strings.Contains(id, "ximalaya") {
		return "listening"
	}
	if strings.Contains(id, "weread") || strings.Contains(id, "kindle") {
		return "reading"
	}
	if e.CoverAspect != nil && *e.CoverAspect == "square" {
		return "listening"
	}
	return "watching"
}
