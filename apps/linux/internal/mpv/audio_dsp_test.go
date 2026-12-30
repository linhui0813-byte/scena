package mpv

import (
	"strings"
	"testing"
)

func TestBuildLavfiEQFilter(t *testing.T) {
	if got := BuildLavfiEQFilter([10]float64{}, 100, false); got != "" {
		t.Fatalf("expected empty filter for flat 100%%, got %q", got)
	}
	if got := BuildLavfiEQFilter([10]float64{}, 0, false); got != "" {
		t.Fatalf("expected empty filter for unset 0%%, got %q", got)
	}
	if got := BuildLavfiEQFilter([10]float64{}, 50, false); got != "lavfi=[volume=0.50]" {
		t.Fatalf("expected attenuation filter for 50%%, got %q", got)
	}
	bands := EQPresetBands("dialogue")
	got := BuildLavfiEQFilter(bands, 125, true)
	if !strings.HasPrefix(got, "lavfi=[") || !strings.HasSuffix(got, "]") {
		t.Fatalf("invalid lavfi wrapper: %q", got)
	}
	if !strings.Contains(got, "equalizer=f=1000:t=q:w=1.41:g=4.0") {
		t.Fatalf("missing 1kHz dialogue lift: %q", got)
	}
	if !strings.Contains(got, "volume=1.25") {
		t.Fatalf("missing audio boost: %q", got)
	}
	if !strings.Contains(got, "acompressor=") {
		t.Fatalf("missing late-night compressor: %q", got)
	}
	// Verify clamping outside [-12, +12].
	over := BuildLavfiEQFilter([10]float64{99, -99}, 500, false)
	if !strings.Contains(over, "g=12.0") || !strings.Contains(over, "g=-12.0") || !strings.Contains(over, "volume=2.00") {
		t.Fatalf("expected clamped EQ & boost, got %q", over)
	}
}

func TestBuildVideoFlipFilter(t *testing.T) {
	if got := BuildVideoFlipFilter(false, false); got != "" {
		t.Fatalf("expected empty, got %q", got)
	}
	if got := BuildVideoFlipFilter(true, false); got != "hflip" {
		t.Fatalf("expected hflip, got %q", got)
	}
	if got := BuildVideoFlipFilter(true, true); got != "hflip,vflip" {
		t.Fatalf("expected hflip,vflip, got %q", got)
	}
}
