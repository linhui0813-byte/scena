package ui

import (
	"os"
	"path/filepath"
	"testing"
)

func TestScrubThumbCacheLRUEvictionAndBucket(t *testing.T) {
	if got := quantizeScrubBucket(-3.5); got != 0 {
		t.Fatalf("expected negative clamped to 0, got %d", got)
	}
	if got := quantizeScrubBucket(7.9); got != 6 {
		t.Fatalf("expected 7.9 quantized to 6, got %d", got)
	}

	dir := t.TempDir()
	c := newScrubThumbCache(dir, 2)
	defer c.Close()

	makeThumb := func(bucket int) string {
		p := c.FilePathFor("/movies/a.mp4", bucket)
		if err := os.WriteFile(p, []byte("jpeg"), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	p0 := makeThumb(0)
	p2 := makeThumb(2)
	p4 := makeThumb(4)

	c.Put("/movies/a.mp4", 0, p0)
	c.Put("/movies/a.mp4", 2, p2)
	// Touch bucket 0 so bucket 2 becomes least recently used.
	if got, ok := c.Get("/movies/a.mp4", 0); !ok || got != p0 {
		t.Fatalf("expected hit for bucket 0, got %q ok=%v", got, ok)
	}
	c.Put("/movies/a.mp4", 4, p4)
	if c.Len() != 2 {
		t.Fatalf("expected LRU capped at 2, got %d", c.Len())
	}
	if _, ok := c.Get("/movies/a.mp4", 2); ok {
		t.Fatal("expected bucket 2 evicted as LRU")
	}
	if _, err := os.Stat(p2); !os.IsNotExist(err) {
		t.Fatalf("expected evicted temp file deleted: %s", filepath.Base(p2))
	}
	if _, ok := c.Get("/movies/a.mp4", 0); !ok {
		t.Fatal("expected bucket 0 retained")
	}
}

func TestShouldExtractScrubThumbGuards(t *testing.T) {
	if _, ok := shouldExtractScrubThumb("/movies/a.mp4", ""); ok {
		t.Fatal("expected fallback when ffmpeg absent")
	}
	if _, ok := shouldExtractScrubThumb("https://cdn.example.com/a.mp4", "/usr/bin/ffmpeg"); ok {
		t.Fatal("expected remote stream skipped")
	}
	if _, ok := shouldExtractScrubThumb("/music/song.flac", "/usr/bin/ffmpeg"); ok {
		t.Fatal("expected audio-only skipped")
	}
	local, ok := shouldExtractScrubThumb("file:///tmp/clip.mp4", "/usr/bin/ffmpeg")
	if !ok || local != "/tmp/clip.mp4" {
		t.Fatalf("expected local video allowed, got %q ok=%v", local, ok)
	}
}
