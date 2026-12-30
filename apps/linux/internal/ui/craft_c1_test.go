package ui

import (
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

func TestResolvePlaybackQueueDoesNotLeakPreviousShowEpisodes(t *testing.T) {
	ep1 := models.LocalMediaItem{Path: "/media/ShowA/S01E01.mkv", Title: "Ep 1", Kind: "tv"}
	ep2 := models.LocalMediaItem{Path: "/media/ShowA/S01E02.mkv", Title: "Ep 2", Kind: "tv"}
	movie := models.LocalMediaItem{Path: "/media/Movie.mkv", Title: "Movie", Kind: "movie"}
	all := []models.LocalMediaItem{ep1, ep2, movie}

	// Inside active show: queues that show's episodes cleanly.
	paths, idx := resolvePlaybackQueue("/media/showa|showa", []models.LocalMediaItem{ep1, ep2}, all, ep2)
	if len(paths) != 2 || idx != 1 || paths[0] != ep1.Path || paths[1] != ep2.Path {
		t.Fatalf("expected show queue [ep1, ep2] idx=1, got %v idx=%d", paths, idx)
	}

	// After leaving show (activeShowKey == "") even if stale activeEpisodes existed: queues allItems.
	paths, idx = resolvePlaybackQueue("", []models.LocalMediaItem{ep1, ep2}, all, movie)
	if len(paths) != 3 || idx != 2 || paths[2] != movie.Path {
		t.Fatalf("expected library queue [ep1, ep2, movie] idx=2, got %v idx=%d", paths, idx)
	}

	// Even with activeShowKey set, playing a non-episode target must NOT queue that show's episodes.
	paths, idx = resolvePlaybackQueue("/media/showa|showa", []models.LocalMediaItem{ep1, ep2}, all, movie)
	if len(paths) != 3 || idx != 2 || paths[2] != movie.Path {
		t.Fatalf("expected movie target to exit stale episode queue, got %v idx=%d", paths, idx)
	}
}

func TestTVShowGroupKeySeparatesSameEpisodeTitleAndGroupsSeasons(t *testing.T) {
	s1 := 1
	s2 := 2
	// Show A has two episodes in Season 1 & Season 2 with distinct episode-specific NFO titles.
	a1 := models.LocalMediaItem{
		Path:      "/lib/Alpha/Season 1/Alpha.S01E01.mkv",
		Title:     "Pilot",
		ShowTitle: "Alpha",
		Kind:      "episode",
		Season:    &s1,
	}
	a2 := models.LocalMediaItem{
		Path:      "/lib/Alpha/Season 2/Alpha.S02E01.mkv",
		Title:     "Aftermath",
		ShowTitle: "Alpha",
		Kind:      "episode",
		Season:    &s2,
	}
	// Show B is a completely different show whose first episode is also titled "Pilot".
	b1 := models.LocalMediaItem{
		Path:      "/lib/Beta/Beta.S01E01.mkv",
		Title:     "Pilot",
		ShowTitle: "Beta",
		Kind:      "episode",
		Season:    &s1,
	}

	ka1, nameA1 := tvShowGroupKey(a1)
	ka2, nameA2 := tvShowGroupKey(a2)
	kb1, nameB1 := tvShowGroupKey(b1)

	if ka1 != ka2 {
		t.Fatalf("expected Alpha S01 & S02 grouped together, got %q vs %q", ka1, ka2)
	}
	if nameA1 != "Alpha" || nameA2 != "Alpha" {
		t.Fatalf("expected Alpha display name, got %q and %q", nameA1, nameA2)
	}
	if ka1 == kb1 {
		t.Fatalf("unrelated shows with 'Pilot' episodes must not merge: both got key %q", ka1)
	}
	if nameB1 != "Beta" {
		t.Fatalf("expected Beta display name, got %q", nameB1)
	}
}

func TestFilterHistoryEntriesHidesHiddenFolders(t *testing.T) {
	entries := []coreabi.WatchHistoryEntry{
		{ID: "a", SourceKind: "local", Title: "Secret Clip", ResumeTarget: "/private/folder/clip.mp4"},
		{ID: "b", SourceKind: "local", Title: "Subfolder Clip", ResumeTarget: "/private/folder/sub/clip2.mp4"},
		{ID: "c", SourceKind: "local", Title: "Public Movie", ResumeTarget: "/public/movie.mp4"},
		{ID: "d", SourceKind: "webChannel", Title: "Streaming", ResumeTarget: "https://www.netflix.com/watch/1"},
	}
	hidden := []string{"/private/folder"}
	visible := filterHistoryEntries(entries, hidden, "all", "", state.IsPathHidden)
	if len(visible) != 2 {
		t.Fatalf("expected 2 visible entries after hiding /private/folder, got %d: %+v", len(visible), visible)
	}
	if visible[0].ID != "c" || visible[1].ID != "d" {
		t.Fatalf("unexpected visible entries: %s, %s", visible[0].ID, visible[1].ID)
	}
}
