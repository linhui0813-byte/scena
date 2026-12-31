package ui

import (
	"slices"
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/state"
)

func TestParityEQPresetsAndWallLayouts(t *testing.T) {
	if !slices.Contains(eqPresetIDs, "custom") {
		t.Fatalf("expected eqPresetIDs to include \"custom\", got %v", eqPresetIDs)
	}
	if !slices.Contains(wallLayoutIDs, "spotlight") || !slices.Contains(wallLayoutIDs, "stageRail") {
		t.Fatalf("expected wallLayoutIDs to include spotlight and stageRail, got %v", wallLayoutIDs)
	}
	minC, maxC, coolC := state.WallPacingDefaults("calm")
	minB, maxB, coolB := state.WallPacingDefaults("balanced")
	minE, maxE, coolE := state.WallPacingDefaults("energetic")
	if !(minC > minB && minB > minE && maxC > maxB && maxB > maxE && coolC > coolB && coolB > coolE) {
		t.Fatalf("expected monotonic pacing presets calm>balanced>energetic, got calm=(%v,%v,%v) balanced=(%v,%v,%v) energetic=(%v,%v,%v)",
			minC, maxC, coolC, minB, maxB, coolB, minE, maxE, coolE)
	}
}

func TestBuildTrimClipArgs(t *testing.T) {
	args := BuildTrimClipArgs("/in.mp4", "/out.mp4", -12.5, 60)
	want := []string{"-y", "-ss", "0.00", "-i", "/in.mp4", "-t", "60.00", "-c", "copy", "-avoid_negative_ts", "make_zero", "/out.mp4"}
	if !slices.Equal(args, want) {
		t.Fatalf("BuildTrimClipArgs = %v, want %v", args, want)
	}
	args2 := BuildTrimClipArgs("/in.mp4", "/out.mp4", 45.25, 120)
	if args2[2] != "45.25" || args2[6] != "120.00" {
		t.Fatalf("unexpected non-clamped trim args: %v", args2)
	}
}
