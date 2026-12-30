package mpv

import (
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func TestLibMPVPlaySyntheticMP4AndRenderRGBA(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("ffmpeg unavailable")
	}
	sample := filepath.Join(t.TempDir(), "synth.mp4")
	cmd := exec.Command("ffmpeg", "-y",
		"-f", "lavfi", "-i", "testsrc=duration=2:size=320x180:rate=15",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=2",
		"-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "ultrafast",
		"-c:a", "aac", "-shortest", sample,
	)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("ffmpeg synth failed: %v\n%s", err, string(out))
	}

	p, err := New(320, 180)
	if err != nil {
		t.Fatalf("mpv.New: %v", err)
	}
	defer p.Close()

	if p.APIVersion() == 0 {
		t.Fatal("expected non-zero mpv client API version")
	}
	if err := p.Load(sample); err != nil {
		t.Fatalf("Load: %v", err)
	}
	p.SetVolume(0) // Silent during headless test.
	p.SetSpeed(1.25)
	p.SetLoop(true)

	var nonZeroPixels int
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		buf, w, h, _, ok := p.RenderFrame(true)
		if ok && w == 320 && h == 180 && len(buf) == 320*180*4 {
			for i := 0; i < len(buf); i += 4 {
				if buf[i] != 0 || buf[i+1] != 0 || buf[i+2] != 0 {
					nonZeroPixels++
				}
			}
			if nonZeroPixels > 1000 {
				break
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	if nonZeroPixels <= 1000 {
		t.Fatalf("expected decoded non-black RGBA pixels from libmpv SW render, got %d", nonZeroPixels)
	}
	snap := p.Snapshot()
	if !snap.Loaded {
		t.Fatalf("expected snapshot.Loaded=true, got %+v", snap)
	}
}

func TestLibMPVFailedLoadClearsLoadedState(t *testing.T) {
	p, err := New(320, 180)
	if err != nil {
		t.Fatalf("mpv.New: %v", err)
	}
	defer p.Close()

	_ = p.Load("/nonexistent/does-not-exist-scena.mp4")
	var gotErr string
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		ev := p.PollEvents()
		if ev.ErrorMsg != "" {
			gotErr = ev.ErrorMsg
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if gotErr == "" {
		t.Fatal("expected MPV_EVENT_END_FILE error for nonexistent media path")
	}
	if p.Snapshot().Loaded {
		t.Fatalf("expected Loaded=false after failed load, got %+v", p.Snapshot())
	}
}
