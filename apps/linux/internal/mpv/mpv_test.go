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
		localPlan.PreferredForwardBufferSeconds != 0 || localPlan.MPVCacheEnabled || localPlan.MPVHLSBitrate != "max" {
		t.Fatalf("unexpected local plan: %+v", localPlan)
	}
	localProps := StartupMPVProperties(localPlan)
	if !slices.Equal(localProps, [][2]string{{"cache", "no"}, {"cache-pause-initial", "no"}}) {
		t.Fatalf("unexpected local mpv props: %v", localProps)
	}

	shortCold := ResolveStreamStartupPlan("https://cdn.example.com/a.m3u8", true, 0, false)
	if shortCold.Profile != ProfileRemoteShortForm || shortCold.WaitToMinimizeStalling ||
		shortCold.InitialCachePauseWaitSeconds != 0 || shortCold.PreferredForwardBufferSeconds != 2.0 ||
		!shortCold.MPVCacheEnabled || shortCold.MPVHLSBitrate != "max" {
		t.Fatalf("unexpected short cold plan: %+v", shortCold)
	}
	shortProps := StartupMPVProperties(shortCold)
	if !slices.Contains(shortProps, [2]string{"cache-pause-initial", "no"}) || !slices.Contains(shortProps, [2]string{"cache-pause", "no"}) {
		t.Fatalf("expected short-form plan (!WaitToMinimizeStalling) not to force cache-pause-initial=yes: %v", shortProps)
	}
	if p := ResolveStreamStartupPlan("https://cdn.example.com/a.m3u8", true, 500_000, true); p.MPVHLSBitrate != "2500000" {
		t.Fatalf("expected warm-start floor 2500000, got %s", p.MPVHLSBitrate)
	}
	if p := ResolveStreamStartupPlan("https://cdn.example.com/a.m3u8", true, 100_000_000, true); p.MPVHLSBitrate != "35000000" {
		t.Fatalf("expected warm-start cap 35000000, got %s", p.MPVHLSBitrate)
	}

	longCold := ResolveStreamStartupPlan("https://cdn.example.com/movie.m3u8", false, 0, false)
	if longCold.MPVHLSBitrate != "max" {
		t.Fatalf("expected cold long-form hls-bitrate=max, got %s", longCold.MPVHLSBitrate)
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
	store.RecordSample("cdn.example.com", 20_000_000, t0+2, false)
	if store.PersistWriteCount() != 1 {
		t.Fatalf("expected throttled persist write count == 1 within 5s window, got %d", store.PersistWriteCount())
	}
	store.Flush()
	if store.PersistWriteCount() != 2 {
		t.Fatalf("expected Flush() to persist dirty sample (count=2), got %d", store.PersistWriteCount())
	}
	est, ok := store.EstimatedBitrateBps("cdn.example.com", t0+20)
	if !ok || math.Abs(est-13_000_000) > 1.0 {
		t.Fatalf("expected host EWMA ~13000000, got %f (ok=%v)", est, ok)
	}
	// Record distinct sample on second host to differentiate host vs global lookup.
	store.RecordSample("beta.example.org", 30_000_000, t0+10, false)
	betaEst, ok := store.EstimatedBitrateBps("beta.example.org", t0+20)
	if !ok || math.Abs(betaEst-30_000_000) > 1.0 {
		t.Fatalf("expected beta host EWMA ~30000000, got %f (ok=%v)", betaEst, ok)
	}
	gEst, ok := store.EstimatedBitrateBps("unknown.example.net", t0+20)
	wantGlobal := 0.30*30_000_000 + 0.70*13_000_000
	if !ok || math.Abs(gEst-wantGlobal) > 1.0 {
		t.Fatalf("expected global EWMA fallback ~%.0f, got %f (ok=%v)", wantGlobal, gEst, ok)
	}

	reloaded := NewBandwidthMemoryStore(path)
	if rEst, ok := reloaded.EstimatedBitrateBps("cdn.example.com", t0+30); !ok || math.Abs(rEst-13_000_000) > 1.0 {
		t.Fatalf("expected persisted EWMA ~13000000, got %f (ok=%v)", rEst, ok)
	}
	// When host expires at t0+2+TTL while global (updated at t0+10) is fresh, it falls back to global.
	if fallbackEst, ok := reloaded.EstimatedBitrateBps("cdn.example.com", t0+2+BandwidthDecayTTLSeconds); !ok || math.Abs(fallbackEst-wantGlobal) > 1.0 {
		t.Fatalf("expected expired host to fall back to fresh global EWMA ~%.0f, got %f (ok=%v)", wantGlobal, fallbackEst, ok)
	}
	if _, ok := reloaded.EstimatedBitrateBps("cdn.example.com", t0+10+BandwidthDecayTTLSeconds); ok {
		t.Fatal("expected host and global samples to expire after 24h TTL")
	}
	if _, ok := reloaded.EstimatedBitrateBps("unknown.example.net", t0+10+BandwidthDecayTTLSeconds); ok {
		t.Fatal("expected global sample to expire after 24h TTL")
	}

	// Steady-state throttled cache-speed filtering.
	if ShouldRecordCacheSpeedSample(false, true, 100, 5_000_000) {
		t.Fatal("expected steady-state full-buffer sample to be rejected")
	}
	if ShouldRecordCacheSpeedSample(false, false, 0, 5_000_000) {
		t.Fatal("expected unknown buffer state without paused-for-cache to be rejected")
	}
	if !ShouldRecordCacheSpeedSample(true, true, 100, 5_000_000) {
		t.Fatal("expected paused-for-cache active fill sample to be accepted")
	}
	if !ShouldRecordCacheSpeedSample(false, true, 65, 5_000_000) {
		t.Fatal("expected partial-buffer (<100%) active fill sample to be accepted")
	}

	// Real wall-clock 1.2s startup deadline helper.
	if ShouldReleaseStartupBufferWait(0.8, true, false, true, false) {
		t.Fatal("expected startup wait NOT to release before 1.2s")
	}
	if !ShouldReleaseStartupBufferWait(1.2, true, false, true, false) {
		t.Fatal("expected startup wait to release at 1.2s while waiting")
	}
	if ShouldReleaseStartupBufferWait(1.5, true, true, false, false) {
		t.Fatal("expected startup wait NOT to release after first frame when not buffering")
	}
	if ShouldReleaseStartupBufferWait(1.5, true, false, true, true) {
		t.Fatal("expected startup wait NOT to release twice")
	}
	if !slices.Equal(StartupDeadlineReleaseProperties(), [][2]string{{"cache-pause-wait", "0"}, {"cache-pause-initial", "no"}}) {
		t.Fatalf("unexpected startup deadline release props: %v", StartupDeadlineReleaseProperties())
	}

	// Next-queue remote preconnect helper.
	q := []string{"https://a.example.com/1.mp4", "https://b.example.com/2.mp4"}
	if got := NextQueueRemotePreconnectURL(q, 0, "None", 60, 100, false); got != "" {
		t.Fatalf("expected no preconnect at 40s remaining, got %q", got)
	}
	if got := NextQueueRemotePreconnectURL(q, 0, "None", 72, 100, false); got != q[1] {
		t.Fatalf("expected preconnect for %q at 28s remaining, got %q", q[1], got)
	}
	if got := NextQueueRemotePreconnectURL(q, 0, "None", 80, 100, true); got != "" {
		t.Fatalf("expected private session never to preconnect, got %q", got)
	}
	if got := NextQueueRemotePreconnectURL(q, 1, "Playlist", 80, 100, false); got != q[0] {
		t.Fatalf("expected playlist wrap preconnect for %q, got %q", q[0], got)
	}

	// Write failure leaves dirty set and does not increment persist write count.
	badPath := t.TempDir() // directory path causes WriteFile to fail
	failStore := NewBandwidthMemoryStore(badPath)
	failStore.RecordSample("err.example.com", 10_000_000, t0, false)
	if failStore.PersistWriteCount() != 0 {
		t.Fatalf("expected failed WriteFile not to increment PersistWriteCount, got %d", failStore.PersistWriteCount())
	}
	failStore.Flush()
	if failStore.PersistWriteCount() != 0 {
		t.Fatalf("expected retry Flush on failed WriteFile to stay 0, got %d", failStore.PersistWriteCount())
	}
}

func TestVideoTrackRecoveryGuardBoundedRetries(t *testing.T) {
	g := newVideoTrackRecoveryGuard(2)
	if g.shouldRestore(false, true, 0, false) {
		t.Fatal("should not restore without loaded media")
	}
	if g.shouldRestore(true, false, 0, false) {
		t.Fatal("should not restore without active render context")
	}
	if g.shouldRestore(true, true, 1, true) {
		t.Fatal("should not restore when vid>0 and vo-configured=true")
	}
	if !g.shouldRestore(true, true, 0, false) {
		t.Fatal("expected restore needed when vid<=0")
	}
	g.recordAttempt()
	if !g.shouldRestore(true, true, 1, false) {
		t.Fatal("expected second restore allowed when vo-configured=false")
	}
	g.recordAttempt()
	if g.shouldRestore(true, true, 0, false) {
		t.Fatal("expected restore blocked after 2 retries per load")
	}
	g.reset()
	if !g.shouldRestore(true, true, 0, false) {
		t.Fatal("expected reset() to re-arm retry budget for new load")
	}
}

func TestAudioOutputDeviceDisconnected(t *testing.T) {
	devs := []AudioDevice{
		{Name: "auto", Description: "Auto"},
		{Name: "pipewire/usb-dac", Description: "USB DAC"},
	}
	if AudioOutputDeviceDisconnected("", devs, true, false) {
		t.Fatal("empty device should not trigger disconnect")
	}
	if AudioOutputDeviceDisconnected("auto", devs, true, false) {
		t.Fatal("auto device should never trigger disconnect")
	}
	if AudioOutputDeviceDisconnected("pipewire/usb-dac", devs, true, false) {
		t.Fatal("present selected device should not trigger disconnect")
	}
	if AudioOutputDeviceDisconnected("pipewire/bt-headphones", devs, true, true) {
		t.Fatal("paused playback should not trigger disconnect auto-pause")
	}
	if AudioOutputDeviceDisconnected("pipewire/bt-headphones", nil, true, false) {
		t.Fatal("empty device list should not trigger false disconnect")
	}
	if !AudioOutputDeviceDisconnected("pipewire/bt-headphones", devs, true, false) {
		t.Fatal("missing selected non-auto device during playback must trigger disconnect")
	}
}

func TestAutoAudioDeviceDisconnect(t *testing.T) {
	initial := []AudioDevice{
		{Name: "auto", Description: "Auto"},
		{Name: "pipewire/usb-dac", Description: "USB DAC"},
		{Name: "pipewire/bt-headphones", Description: "BT Headphones"},
	}
	// First poll snapshots active device and physical device list without false trigger.
	lost, disc, resolved, prevDevs := evaluateAutoAudioDeviceDisconnect("", nil, "auto", initial, true, false)
	if disc || lost != "" || resolved != "pipewire/usb-dac" || len(prevDevs) != 2 {
		t.Fatalf("unexpected initial snapshot: lost=%q disc=%v resolved=%q len=%d", lost, disc, resolved, len(prevDevs))
	}
	// Hot-plugging a new device must not trigger disconnect.
	withExtra := append(append([]AudioDevice(nil), initial...), AudioDevice{Name: "alsa/hdmi", Description: "HDMI"})
	lost, disc, resolved, prevDevs = evaluateAutoAudioDeviceDisconnect(resolved, prevDevs, "auto", withExtra, true, false)
	if disc || lost != "" || len(prevDevs) != 3 {
		t.Fatalf("expected no disconnect on plug-in, got lost=%q disc=%v len=%d", lost, disc, len(prevDevs))
	}
	// Unplugging a physical device (count drops) while playing must trigger disconnect.
	dropped := []AudioDevice{
		{Name: "auto", Description: "Auto"},
		{Name: "pipewire/usb-dac", Description: "USB DAC"},
		{Name: "alsa/hdmi", Description: "HDMI"},
	}
	lost, disc, resolved, prevDevs = evaluateAutoAudioDeviceDisconnect(resolved, prevDevs, "auto", dropped, true, false)
	if !disc || lost != "pipewire/bt-headphones" {
		t.Fatalf("expected bt-headphones disconnect when count drops, got lost=%q disc=%v", lost, disc)
	}
	// Previously resolved explicit audio-device disappearing while playing must trigger disconnect.
	_, disc2, resolved2, prevDevs2 := evaluateAutoAudioDeviceDisconnect("", nil, "pipewire/bt-headphones", initial, true, false)
	if disc2 || resolved2 != "pipewire/bt-headphones" {
		t.Fatalf("expected snapshot of resolved audio-device, got disc=%v resolved=%q", disc2, resolved2)
	}
	onlyDAC := []AudioDevice{
		{Name: "auto", Description: "Auto"},
		{Name: "pipewire/usb-dac", Description: "USB DAC"},
	}
	lost, disc, _, _ = evaluateAutoAudioDeviceDisconnect(resolved2, prevDevs2, "auto", onlyDAC, true, false)
	if !disc || lost != "pipewire/bt-headphones" {
		t.Fatalf("expected resolved device disconnect, got lost=%q disc=%v", lost, disc)
	}
	// Paused playback must not trigger auto-pause.
	if _, disc, _, _ = evaluateAutoAudioDeviceDisconnect(resolved2, prevDevs2, "auto", onlyDAC, true, true); disc {
		t.Fatal("paused playback must not trigger auto audio disconnect")
	}
	// Transient empty list must preserve prior snapshot and not false-trigger.
	lost, disc, keptResolved, keptDevs := evaluateAutoAudioDeviceDisconnect(resolved2, prevDevs2, "auto", nil, true, false)
	if disc || lost != "" || keptResolved != resolved2 || len(keptDevs) != len(prevDevs2) {
		t.Fatal("empty device list must not trigger disconnect or wipe snapshot")
	}
}
