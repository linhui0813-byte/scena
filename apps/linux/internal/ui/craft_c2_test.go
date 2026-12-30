package ui

import (
	"math"
	"strings"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/mpv"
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
	score := 8.1
	votes := 785432
	tip := formatVotesTooltip("IMDb", &score, &votes, "Open in IMDb channel")
	if !strings.Contains(tip, "8.1/10") || !strings.Contains(tip, "785.4K votes") || !strings.Contains(tip, "Open in IMDb channel") {
		t.Fatalf("unexpected tooltip: %q", tip)
	}
	if got := formatCompactCount(1_460_000); got != "1.5M" {
		t.Fatalf("expected 1.5M, got %q", got)
	}
}
