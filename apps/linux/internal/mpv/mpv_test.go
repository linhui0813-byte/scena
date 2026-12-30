package mpv

import (
	"math"
	"os/exec"
	"path/filepath"
	"slices"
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

func TestLoadFileCommandArgsPortability(t *testing.T) {
	cases := []struct {
		name string
		api  uint64
		uri  string
		pos  float64
		want []string
	}{
		{
			name: "zero_start_037",
			api:  0x20002,
			uri:  "/tmp/a.mp4",
			pos:  0,
			want: []string{"loadfile", "/tmp/a.mp4", "replace"},
		},
		{
			name: "zero_start_038",
			api:  0x20003,
			uri:  "/tmp/a.mp4",
			pos:  0,
			want: []string{"loadfile", "/tmp/a.mp4", "replace"},
		},
		{
			name: "seek_mpv_037_no_index",
			api:  0x20002,
			uri:  "/tmp/a.mp4",
			pos:  12.5,
			want: []string{"loadfile", "/tmp/a.mp4", "replace", "start=12.500"},
		},
		{
			name: "seek_mpv_038_with_index",
			api:  0x20003,
			uri:  "/tmp/a.mp4",
			pos:  12.5,
			want: []string{"loadfile", "/tmp/a.mp4", "replace", "-1", "start=12.500"},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := loadFileCommandArgs(tc.api, tc.uri, tc.pos)
			if !slices.Equal(got, tc.want) {
				t.Fatalf("loadFileCommandArgs(%#x, %q, %.2f) = %v, want %v", tc.api, tc.uri, tc.pos, got, tc.want)
			}
		})
	}
}

func TestStreamStartupPolicyAndBandwidthMemory(t *testing.T) {
	localPlan := ResolveStreamStartupPlan("/tmp/movie.mp4", false, 20_000_000, true)
	if localPlan.Profile != ProfileLocalFile || localPlan.WaitToMinimizeStalling || localPlan.InitialCachePauseWaitSeconds != 0 ||
		localPlan.PreferredForwardBufferSeconds != 0 || localPlan.MPVCacheEnabled || localPlan.MPVHLSBitrate != "auto" {
		t.Fatalf("unexpected local plan: %+v", localPlan)
	}
	localProps := StartupMPVProperties(localPlan)
	if !slices.Equal(localProps, [][2]string{{"cache", "no"}, {"cache-pause-initial", "no"}}) {
		t.Fatalf("unexpected local mpv props: %v", localProps)
	}

	shortCold := ResolveStreamStartupPlan("https://cdn.example.com/a.m3u8", true, 0, false)
	if shortCold.Profile != ProfileRemoteShortForm || shortCold.WaitToMinimizeStalling ||
		shortCold.InitialCachePauseWaitSeconds != 0 || shortCold.PreferredForwardBufferSeconds != 2.0 ||
		!shortCold.MPVCacheEnabled || shortCold.MPVHLSBitrate != "auto" {
		t.Fatalf("unexpected short cold plan: %+v", shortCold)
	}
	if p := ResolveStreamStartupPlan("https://cdn.example.com/a.m3u8", true, 500_000, true); p.MPVHLSBitrate != "2500000" {
		t.Fatalf("expected warm-start floor 2500000, got %s", p.MPVHLSBitrate)
	}
	if p := ResolveStreamStartupPlan("https://cdn.example.com/a.m3u8", true, 100_000_000, true); p.MPVHLSBitrate != "35000000" {
		t.Fatalf("expected warm-start cap 35000000, got %s", p.MPVHLSBitrate)
	}

	longMid := ResolveStreamStartupPlan("https://cdn.example.com/movie.m3u8", false, 10_000_000, true)
	if longMid.Profile != ProfileRemoteLongForm || !longMid.WaitToMinimizeStalling ||
		longMid.InitialCachePauseWaitSeconds != 1.2 || longMid.PreferredForwardBufferSeconds != 6.0 ||
		longMid.MPVHLSBitrate != "7000000" {
		t.Fatalf("unexpected long mid plan: %+v", longMid)
	}
	longHigh := ResolveStreamStartupPlan("https://cdn.example.com/movie.m3u8", false, 20_000_000, true)
	if longHigh.MPVHLSBitrate != "max" {
		t.Fatalf("expected hls-bitrate=max, got %s", longHigh.MPVHLSBitrate)
	}
	longProps := StartupMPVProperties(longHigh)
	wantLong := [][2]string{
		{"cache", "yes"},
		{"cache-secs", "15"},
		{"demuxer-readahead-secs", "10"},
		{"demuxer-max-bytes", "64MiB"},
		{"cache-pause", "yes"},
		{"cache-pause-initial", "yes"},
		{"cache-pause-wait", "1.2"},
		{"hls-bitrate", "max"},
	}
	if !slices.Equal(longProps, wantLong) {
		t.Fatalf("unexpected long mpv props: %v", longProps)
	}

	path := filepath.Join(t.TempDir(), "bw.json")
	store := NewBandwidthMemoryStore(path)
	t0 := 1_700_000_000.0
	for _, bad := range []float64{0, -100, math.NaN(), math.Inf(1), 2_500_000_000} {
		store.RecordSample("cdn.example.com", bad, t0, false)
	}
	store.RecordSample("cdn.example.com", 50_000_000, t0, true)
	if _, ok := store.EstimatedBitrateBps("cdn.example.com", t0); ok {
		t.Fatal("expected invalid/private samples to be ignored")
	}

	store.RecordSample("CDN.Example.COM", 10_000_000, t0, false)
	store.RecordSample("cdn.example.com", 20_000_000, t0+10, false)
	est, ok := store.EstimatedBitrateBps("cdn.example.com", t0+20)
	if !ok || math.Abs(est-13_000_000) > 1.0 {
		t.Fatalf("expected host EWMA ~13000000, got %f (ok=%v)", est, ok)
	}
	gEst, ok := store.EstimatedBitrateBps("other.example.org", t0+20)
	if !ok || math.Abs(gEst-13_000_000) > 1.0 {
		t.Fatalf("expected global EWMA fallback ~13000000, got %f (ok=%v)", gEst, ok)
	}

	reloaded := NewBandwidthMemoryStore(path)
	if rEst, ok := reloaded.EstimatedBitrateBps("cdn.example.com", t0+30); !ok || math.Abs(rEst-13_000_000) > 1.0 {
		t.Fatalf("expected persisted EWMA ~13000000, got %f (ok=%v)", rEst, ok)
	}
	if _, ok := reloaded.EstimatedBitrateBps("cdn.example.com", t0+10+BandwidthDecayTTLSeconds); ok {
		t.Fatal("expected host sample to expire after 24h TTL")
	}
	if _, ok := reloaded.EstimatedBitrateBps("other.example.org", t0+10+BandwidthDecayTTLSeconds); ok {
		t.Fatal("expected global sample to expire after 24h TTL")
	}
}
