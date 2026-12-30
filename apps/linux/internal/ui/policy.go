package ui

import (
	"strings"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
)

// NextSidebarState computes the next (collapsed, showContent) values for AdwNavigationSplitView (P0-6).
// In wide desktop mode, toggling hides/shows the sidebar WITHOUT ever setting (collapsed=true, showContent=false),
// which previously expanded the sidebar full-screen on the 2nd click.
func NextSidebarState(narrow, collapsed, showContent bool) (nextCollapsed, nextShowContent bool) {
	if narrow {
		return true, !showContent
	}
	if collapsed {
		return false, true
	}
	return true, true
}

// StageAudioAction describes audio exclusion state transitions when navigating to destKind (P0-2, P1-7).
type StageAudioAction struct {
	PauseCinema     bool
	PauseVideoWall  bool
	PauseWebChannel bool
	MuteWebChannel  bool
	ActiveStage     string
}

// PlanStageAudio computes deterministic mutual-exclusion audio policy on route navigation.
// Ensures returning to a WebChannel explicitly unmutes it (P0-2) and leaving WebChannel/VideoWall
// pauses background playback (P1-7).
func PlanStageAudio(destKind string) StageAudioAction {
	switch destKind {
	case "cinema":
		return StageAudioAction{
			PauseCinema:     false,
			PauseVideoWall:  true,
			PauseWebChannel: true,
			MuteWebChannel:  true,
			ActiveStage:     "cinema",
		}
	case "channel":
		return StageAudioAction{
			PauseCinema:     true,
			PauseVideoWall:  true,
			PauseWebChannel: false,
			MuteWebChannel:  false,
			ActiveStage:     "webchannel",
		}
	case "videowall":
		return StageAudioAction{
			PauseCinema:     true,
			PauseVideoWall:  false,
			PauseWebChannel: true,
			MuteWebChannel:  true,
			ActiveStage:     "videowall",
		}
	default:
		// Browsing library/recently-enjoyed/podcasts stops background video stages cleanly
		// while preserving active Cinema audio (e.g., listening to a podcast while browsing).
		return StageAudioAction{
			PauseCinema:     false,
			PauseVideoWall:  true,
			PauseWebChannel: true,
			MuteWebChannel:  true,
			ActiveStage:     "cinema",
		}
	}
}

// CEF cef_event_flags_t mouse button flags (include/internal/cef_types_input.h).
const (
	CEFEventFlagLeftMouse   = 1 << 4
	CEFEventFlagMiddleMouse = 1 << 5
	CEFEventFlagRightMouse  = 1 << 6
)

// MouseButtonFlag converts GTK button index (1=left, 2=middle, 3=right) into CEF modifier bitmask.
func MouseButtonFlag(btn int) int {
	switch btn {
	case 1:
		return CEFEventFlagLeftMouse
	case 2:
		return CEFEventFlagMiddleMouse
	case 3:
		return CEFEventFlagRightMouse
	default:
		return 0
	}
}

// ClampScaleFactor clamps HiDPI scaleFactor into [1.0, 4.0] matching CEF clamp_scale_factor.
func ClampScaleFactor(sf float64) float64 {
	if !(sf >= 1.0) {
		return 1.0
	}
	if sf > 4.0 {
		return 4.0
	}
	return sf
}

// MapWidgetToBrowserScaled converts GtkPicture logical widget coordinates through ContentFitContain
// letterboxing into CEF logical view coordinates accounting for HiDPI device_scale_factor.
func MapWidgetToBrowserScaled(wx, wy, ww, wh, fw, fh, scaleFactor float64) (int, int, bool) {
	if scaleFactor < 1.0 {
		scaleFactor = 1.0
	}
	logicalFW := fw / scaleFactor
	logicalFH := fh / scaleFactor
	if ww <= 0 || wh <= 0 || logicalFW <= 0 || logicalFH <= 0 {
		return int(wx), int(wy), true
	}
	scale := ww / logicalFW
	if sy := wh / logicalFH; sy < scale {
		scale = sy
	}
	rw := logicalFW * scale
	rh := logicalFH * scale
	ox := (ww - rw) / 2.0
	oy := (wh - rh) / 2.0
	if wx < ox || wy < oy || wx > ox+rw || wy > oy+rh {
		return 0, 0, false
	}
	return int((wx - ox) / scale), int((wy - oy) / scale), true
}

// ActiveSubtitleText collects and stacks ALL overlapping cues at posSec (deduplicated),
// matching Rust core subtitle::cue_text for bilingual subtitles (P2).
func ActiveSubtitleText(cues []coreabi.SubtitleCue, posSec float64) string {
	if len(cues) == 0 || posSec < 0 {
		return ""
	}
	var lines []string
	seen := make(map[string]bool, 2)
	for _, c := range cues {
		if posSec >= c.StartTime && posSec < c.EndTime {
			t := strings.TrimSpace(c.Text)
			if t != "" && !seen[t] {
				seen[t] = true
				lines = append(lines, t)
			}
		}
	}
	return strings.Join(lines, "\n")
}
