package extplugin

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestInspectSidecarWithRealYtDlpPlugin(t *testing.T) {
	exe := LocateYtDlpExecutable()
	if exe == "" {
		t.Skip("plugins/yt-dlp/bin/scena-ytdlp not found")
	}
	dir := t.TempDir()
	media := filepath.Join(dir, "sample.mp4")
	if err := os.WriteFile(media, []byte("stub"), 0o644); err != nil {
		t.Fatal(err)
	}
	info := map[string]any{
		"title":    "Heat Demo",
		"duration": 100.0,
		"heatmap": []map[string]any{
			{"start_time": 0, "end_time": 20, "value": 0.1},
			{"start_time": 20, "end_time": 40, "value": 0.9},
			{"start_time": 40, "end_time": 60, "value": 0.2},
			{"start_time": 60, "end_time": 80, "value": 0.8},
			{"start_time": 80, "end_time": 100, "value": 0.1},
		},
	}
	b, _ := json.Marshal(info)
	if err := os.WriteFile(filepath.Join(dir, "sample.info.json"), b, 0o644); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	res, err := InspectSidecar(ctx, exe, media, 100.0)
	if err != nil {
		t.Fatalf("InspectSidecar: %v", err)
	}
	if res == nil || res.Overlay == nil || len(res.Overlay.Curve) < 2 {
		t.Fatalf("expected non-empty heatmap curve, got %+v", res)
	}
}
