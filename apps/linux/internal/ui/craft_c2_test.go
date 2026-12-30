package ui

import (
	"math"
	"strings"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

func TestComputeStageRailGeometry(t *testing.T) {
	hero, rail := ComputeStageRailGeometry(1000, 600, 4)
	if hero.W != 740 || hero.H != 600 || hero.X != 0 || hero.Y != 0 {
		t.Fatalf("expected 74%% hero stage 740x600, got %+v", hero)
	}
	if len(rail) != 3 {
		t.Fatalf("expected 3 rail slots, got %d", len(rail))
	}
	if rail[0].X != 740 || rail[0].W != 260 || rail[0].H != 200 {
		t.Fatalf("unexpected first rail slot: %+v", rail[0])
	}
	if rail[2].Y != 400 || rail[2].H != 200 {
		t.Fatalf("unexpected last rail slot: %+v", rail[2])
	}

	singleHero, singleRail := ComputeStageRailGeometry(1280, 720, 1)
	if singleHero.W != 1280 || len(singleRail) != 0 {
		t.Fatalf("expected full width for 1 tile, got hero=%+v rail=%d", singleHero, len(singleRail))
	}
}

func TestInterpolateCrossfadeStep(t *testing.T) {
	out0, in0 := InterpolateCrossfadeStep(0, 400)
	if math.Abs(out0-100) > 0.01 || math.Abs(in0) > 0.01 {
		t.Fatalf("expected (100,0) at t=0, got (%f,%f)", out0, in0)
	}
	outMid, inMid := InterpolateCrossfadeStep(200, 400)
	if math.Abs(outMid-70.71) > 0.2 || math.Abs(inMid-70.71) > 0.2 {
		t.Fatalf("expected equal-power ~70.7%% at midpoint, got (%f,%f)", outMid, inMid)
	}
	outEnd, inEnd := InterpolateCrossfadeStep(400, 400)
	if math.Abs(outEnd) > 0.01 || math.Abs(inEnd-100) > 0.01 {
		t.Fatalf("expected (0,100) at t=400ms, got (%f,%f)", outEnd, inEnd)
	}
}

func TestHeatPeakSelection(t *testing.T) {
	curve := []float64{0.1, 0.2, 0.85, 0.3, 0.95, 0.2}
	first := FindFirstHeatPeak(curve, 0.72)
	if math.Abs(first-0.4) > 0.01 {
		t.Fatalf("expected first peak at index 2/5 (0.4), got %f", first)
	}
	randPt := PickRandomHeatPoint(curve, 1)
	if math.Abs(randPt-0.8) > 0.01 {
		t.Fatalf("expected second peak at index 4/5 (0.8) for seed=1, got %f", randPt)
	}
}

func TestCanvasRenderOverlays(t *testing.T) {
	scrub := RenderScrubberOverlayRGBA(200, 16, 100, []mpv.Chapter{{Title: "Intro", Time: 25}, {Title: "Act II", Time: 60}}, 20, 50)
	if len(scrub) != 200*16*4 {
		t.Fatalf("unexpected scrubber buffer size: %d", len(scrub))
	}
	nonZero := 0
	for i := 3; i < len(scrub); i += 4 {
		if scrub[i] > 0 {
			nonZero++
		}
	}
	if nonZero < 50 {
		t.Fatalf("expected visible A-B loop & chapter ticks, got %d opaque pixels", nonZero)
	}

	heat := RenderHeatmapCurveRGBA(240, 24, []float64{0.1, 0.4, 0.95, 0.3, 0.7}, 0.5, []float64{0.25, 0.75})
	if len(heat) != 240*24*4 {
		t.Fatalf("unexpected heatmap buffer size: %d", len(heat))
	}
	goldHits := 0
	for i := 0; i < len(heat); i += 4 {
		if heat[i] > 230 && heat[i+1] > 180 && heat[i+2] < 130 && heat[i+3] > 200 {
			goldHits++
		}
	}
	if goldHits < 10 {
		t.Fatalf("expected visible gold bookmark diamonds, got %d pixels", goldHits)
	}
}

func TestVotesTooltipFormatting(t *testing.T) {
	t.Cleanup(state.ResetI18nCache)
	t.Setenv("LANGUAGE", "en")
	t.Setenv("LC_ALL", "")
	t.Setenv("LC_MESSAGES", "")
	t.Setenv("LANG", "en_US.UTF-8")
	state.ResetI18nCache()

	score := 8.1
	votes := 785432
	tip := formatVotesTooltip("IMDb", &score, &votes, "Open in IMDb channel")
	if !strings.Contains(tip, "8.1/10") || !strings.Contains(tip, "785.4K votes") || !strings.Contains(tip, "Open in IMDb channel") {
		t.Fatalf("unexpected tooltip: %q", tip)
	}
	if got := formatCompactCount(1_460_000); got != "1.5M" {
		t.Fatalf("expected 1.5M, got %q", got)
	}

	t.Setenv("LANGUAGE", "zh_CN:en")
	t.Setenv("LC_ALL", "zh_CN.UTF-8")
	t.Setenv("LANG", "zh_CN.UTF-8")
	state.ResetI18nCache()
	zhTip := formatVotesTooltip("IMDb", &score, &votes, "")
	if !strings.Contains(zhTip, "785.4K 人评分") {
		t.Fatalf("unexpected zh_CN tooltip: %q", zhTip)
	}
}

func TestNextStageTileIDPrefersPreCue(t *testing.T) {
	tiles := []models.TubeWallTile{{ID: "a"}, {ID: "b"}, {ID: "c"}}
	if got := nextStageTileID(tiles, "a", "c"); got != "c" {
		t.Fatalf("expected pre-cued tile c, got %q", got)
	}
	if got := nextStageTileID(tiles, "a", "missing"); got != "b" {
		t.Fatalf("expected round-robin fallback b, got %q", got)
	}
	if got := nextStageTileID(tiles, "a", "a"); got != "b" {
		t.Fatalf("expected round-robin fallback b when pre-cue matches active, got %q", got)
	}
}

func TestFadeParticipantActions(t *testing.T) {
	// A(0)->B(1) interrupted by B(1)->C(2) must mute & reset A(0).
	mutes := fadeParticipantActions(true, 0, 1, 1, 2)
	if len(mutes) != 1 || mutes[0] != 0 {
		t.Fatalf("expected slot 0 muted, got %v", mutes)
	}
	// A(0)->B(1) interrupted by X(2)->C(3) must mute both A(0) and B(1).
	both := fadeParticipantActions(true, 0, 1, 2, 3)
	if len(both) != 2 || both[0] != 0 || both[1] != 1 {
		t.Fatalf("expected slots 0 and 1 muted, got %v", both)
	}
}

func TestResolveAudioDSPConfigGatesEQOnEnabled(t *testing.T) {
	bands, boost, lateNight := resolveAudioDSPConfig(models.Preferences{
		AudioEQEnabled: false,
		AudioEQPreset:  "lateNight",
		AudioEQBands:   [10]float64{5, 5, 5, 5, 5, 5, 5, 5, 5, 5},
		AudioBoostPct:  150,
	})
	if bands != ([10]float64{}) || lateNight || boost != 150 {
		t.Fatalf("expected EQ & compressor disabled while boost=150 kept, got bands=%v boost=%v lateNight=%v", bands, boost, lateNight)
	}
	af := mpv.BuildLavfiEQFilter(bands, boost, lateNight)
	if af != "lavfi=[volume=1.50]" {
		t.Fatalf("expected boost-only filter, got %q", af)
	}
}

func TestMatchPresetSpeedIndexAndQueueNext(t *testing.T) {
	presets := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
	if idx, ok := matchPresetSpeedIndex(1.5, presets); !ok || idx != 3 {
		t.Fatalf("expected preset index 3 for 1.5x, got idx=%d ok=%v", idx, ok)
	}
	if _, ok := matchPresetSpeedIndex(3.0, presets); ok {
		t.Fatal("unlisted rate 3.0x must NOT map to a preset dropdown entry")
	}
	if got := nextQueueIndex(3, 2, "None", false, nil); got != -1 {
		t.Fatalf("expected stop at end for LoopStatus=None, got %d", got)
	}
	if got := nextQueueIndex(3, 2, "Playlist", false, nil); got != 0 {
		t.Fatalf("expected wrap to 0 for LoopStatus=Playlist, got %d", got)
	}
	if got := nextQueueIndex(3, 1, "None", true, func(n int) int { return 0 }); got == 1 || got < 0 || got >= 3 {
		t.Fatalf("expected shuffled index != current (1), got %d", got)
	}
}

func TestFormatAudioDelayLabel(t *testing.T) {
	if got := formatAudioDelayLabel(0); got != "0ms" {
		t.Fatalf("expected 0ms, got %q", got)
	}
	if got := formatAudioDelayLabel(50); got != "+50ms" {
		t.Fatalf("expected +50ms, got %q", got)
	}
	if got := formatAudioDelayLabel(-50); got != "-50ms" {
		t.Fatalf("expected -50ms, got %q", got)
	}
}
