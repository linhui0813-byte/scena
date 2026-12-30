package mpv

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
)

const (
	StartupWaitCapSeconds          = 1.2
	SpinnerDelayMilliseconds       = 400
	BandwidthDecayTTLSeconds       = 86400.0
	EWMAAlpha                      = 0.30
	WarmStartSafetyFactor          = 0.70
	MinWarmStartBitrateBps         = 2_500_000.0
	MaxWarmStartBitrateBps         = 35_000_000.0
	MaxValidSampleBitrateBps       = 2_000_000_000.0
	HighBitrateMaxThresholdBps     = 12_000_000.0
	NextQueuePreconnectLeadSeconds = 30.0
	GlobalBandwidthKey             = "__global__"
)

// StreamStartupProfile classifies startup buffering policy.
type StreamStartupProfile string

const (
	ProfileLocalFile       StreamStartupProfile = "localFile"
	ProfileRemoteShortForm StreamStartupProfile = "remoteShortForm"
	ProfileRemoteLongForm  StreamStartupProfile = "remoteLongForm"
)

// StreamStartupPlan holds resolved playback startup options.
type StreamStartupPlan struct {
	Profile                       StreamStartupProfile
	WaitToMinimizeStalling        bool
	InitialCachePauseWaitSeconds  float64
	PreferredForwardBufferSeconds float64
	MPVCacheEnabled               bool
	MPVHLSBitrate                 string
	WarmStartBitrateBps           float64
	HasWarmStartBitrate           bool
}

// IsRemoteHTTPURI reports whether raw uses http:// or https://.
func IsRemoteHTTPURI(raw string) bool {
	lower := strings.ToLower(strings.TrimSpace(raw))
	return strings.HasPrefix(lower, "http://") || strings.HasPrefix(lower, "https://")
}

// HostFromURI extracts a normalized lowercase host from an HTTP(S) URI.
func HostFromURI(raw string) string {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return ""
	}
	return normalizeBandwidthHost(u.Hostname())
}

// WarmStartBitrate computes the clamped 0.70x warm-start bitrate target.
func WarmStartBitrate(estimatedBps float64, hasEstimate bool) (float64, bool) {
	if !hasEstimate || math.IsNaN(estimatedBps) || math.IsInf(estimatedBps, 0) || estimatedBps <= 0 {
		return 0, false
	}
	scaled := estimatedBps * WarmStartSafetyFactor
	if scaled < MinWarmStartBitrateBps {
		scaled = MinWarmStartBitrateBps
	} else if scaled > MaxWarmStartBitrateBps {
		scaled = MaxWarmStartBitrateBps
	}
	return scaled, true
}

// ResolveStreamStartupPlan selects the startup plan for a URI and optional throughput estimate.
func ResolveStreamStartupPlan(uri string, isShortForm bool, estimatedBps float64, hasEstimate bool) StreamStartupPlan {
	if !IsRemoteHTTPURI(uri) {
		return StreamStartupPlan{
			Profile:                       ProfileLocalFile,
			WaitToMinimizeStalling:        false,
			InitialCachePauseWaitSeconds:  0,
			PreferredForwardBufferSeconds: 0,
			MPVCacheEnabled:               false,
			MPVHLSBitrate:                 "auto",
		}
	}

	warm, hasWarm := WarmStartBitrate(estimatedBps, hasEstimate)
	if isShortForm {
		hls := "auto"
		if hasWarm {
			hls = strconv.FormatInt(int64(math.Round(warm)), 10)
		}
		return StreamStartupPlan{
			Profile:                       ProfileRemoteShortForm,
			WaitToMinimizeStalling:        false,
			InitialCachePauseWaitSeconds:  0,
			PreferredForwardBufferSeconds: 2.0,
			MPVCacheEnabled:               true,
			MPVHLSBitrate:                 hls,
			WarmStartBitrateBps:           warm,
			HasWarmStartBitrate:           hasWarm,
		}
	}

	hls := "auto"
	if hasWarm {
		if warm >= HighBitrateMaxThresholdBps {
			hls = "max"
		} else {
			hls = strconv.FormatInt(int64(math.Round(warm)), 10)
		}
	}
	return StreamStartupPlan{
		Profile:                       ProfileRemoteLongForm,
		WaitToMinimizeStalling:        true,
		InitialCachePauseWaitSeconds:  StartupWaitCapSeconds,
		PreferredForwardBufferSeconds: 6.0,
		MPVCacheEnabled:               true,
		MPVHLSBitrate:                 hls,
		WarmStartBitrateBps:           warm,
		HasWarmStartBitrate:           hasWarm,
	}
}

// StartupMPVProperties maps a resolved StreamStartupPlan to libmpv runtime properties.
func StartupMPVProperties(plan StreamStartupPlan) [][2]string {
	if !plan.MPVCacheEnabled {
		return [][2]string{
			{"cache", "no"},
			{"cache-pause-initial", "no"},
		}
	}
	wait := plan.InitialCachePauseWaitSeconds
	if wait < 0 {
		wait = 0
	}
	return [][2]string{
		{"cache", "yes"},
		{"cache-secs", "15"},
		{"demuxer-readahead-secs", "10"},
		{"demuxer-max-bytes", "64MiB"},
		{"cache-pause", "yes"},
		{"cache-pause-initial", "yes"},
		{"cache-pause-wait", fmt.Sprintf("%.1f", wait)},
		{"hls-bitrate", plan.MPVHLSBitrate},
	}
}

type bandwidthSample struct {
	EWMABps           float64 `json:"ewmaBps"`
	UpdatedAtEpochSec float64 `json:"updatedAtEpochSec"`
}

// BandwidthMemoryStore persists per-host and global EWMA throughput estimates with a 24h TTL.
type BandwidthMemoryStore struct {
	mu      sync.Mutex
	path    string
	samples map[string]bandwidthSample
}

// DefaultBandwidthMemoryPath returns the XDG config JSON path for Scena bandwidth memory.
func DefaultBandwidthMemoryPath() string {
	cfgDir, err := os.UserConfigDir()
	if err != nil || strings.TrimSpace(cfgDir) == "" {
		return ""
	}
	return filepath.Join(cfgDir, "scena", "bandwidth-memory.json")
}

// NewBandwidthMemoryStore constructs a store loaded from path (or memory-only when path is empty).
func NewBandwidthMemoryStore(path string) *BandwidthMemoryStore {
	s := &BandwidthMemoryStore{
		path:    strings.TrimSpace(path),
		samples: make(map[string]bandwidthSample),
	}
	if s.path != "" {
		if raw, err := os.ReadFile(s.path); err == nil {
			var decoded map[string]bandwidthSample
			if json.Unmarshal(raw, &decoded) == nil && decoded != nil {
				s.samples = decoded
			}
		}
	}
	return s
}

func (s *BandwidthMemoryStore) RecordSample(host string, bitsPerSecond float64, nowEpochSec float64, isPrivate bool) {
	if s == nil || isPrivate {
		return
	}
	if math.IsNaN(nowEpochSec) || math.IsInf(nowEpochSec, 0) ||
		math.IsNaN(bitsPerSecond) || math.IsInf(bitsPerSecond, 0) ||
		bitsPerSecond <= 0 || bitsPerSecond > MaxValidSampleBitrateBps {
		return
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	s.updateLocked(GlobalBandwidthKey, bitsPerSecond, nowEpochSec)
	if norm := normalizeBandwidthHost(host); norm != "" {
		s.updateLocked(norm, bitsPerSecond, nowEpochSec)
	}
	s.persistLocked()
}

func (s *BandwidthMemoryStore) EstimatedBitrateBps(host string, nowEpochSec float64) (float64, bool) {
	if s == nil || math.IsNaN(nowEpochSec) || math.IsInf(nowEpochSec, 0) {
		return 0, false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if norm := normalizeBandwidthHost(host); norm != "" {
		if sample, ok := s.samples[norm]; ok && isBandwidthSampleFresh(sample, nowEpochSec) {
			return sample.EWMABps, true
		}
	}
	if global, ok := s.samples[GlobalBandwidthKey]; ok && isBandwidthSampleFresh(global, nowEpochSec) {
		return global.EWMABps, true
	}
	return 0, false
}

func (s *BandwidthMemoryStore) updateLocked(key string, sampleBps float64, nowEpochSec float64) {
	next := sampleBps
	if existing, ok := s.samples[key]; ok && isBandwidthSampleFresh(existing, nowEpochSec) {
		next = EWMAAlpha*sampleBps + (1.0-EWMAAlpha)*existing.EWMABps
	}
	s.samples[key] = bandwidthSample{
		EWMABps:           next,
		UpdatedAtEpochSec: nowEpochSec,
	}
}

func (s *BandwidthMemoryStore) persistLocked() {
	if s.path == "" {
		return
	}
	raw, err := json.Marshal(s.samples)
	if err != nil {
		return
	}
	_ = os.MkdirAll(filepath.Dir(s.path), 0o755)
	_ = os.WriteFile(s.path, raw, 0o600)
}

func isBandwidthSampleFresh(sample bandwidthSample, nowEpochSec float64) bool {
	if math.IsNaN(sample.EWMABps) || math.IsInf(sample.EWMABps, 0) || sample.EWMABps <= 0 ||
		math.IsNaN(sample.UpdatedAtEpochSec) || math.IsInf(sample.UpdatedAtEpochSec, 0) {
		return false
	}
	age := nowEpochSec - sample.UpdatedAtEpochSec
	return age >= 0 && age < BandwidthDecayTTLSeconds
}

func normalizeBandwidthHost(raw string) string {
	return strings.ToLower(strings.TrimSpace(raw))
}

// AudioDevice describes an audio output device exposed by libmpv.
type AudioDevice struct {
	Name        string
	Description string
}

// Chapter describes an embedded media chapter reported by libmpv.
type Chapter struct {
	Title string
	Time  float64
}

func (p *Player) SetAudioDelay(sec float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.setDoubleLocked("audio-delay", sec)
	}
}

func (p *Player) AudioDelay() float64 {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return 0
	}
	return p.getDoubleLocked("audio-delay")
}

func (p *Player) AudioDevices() []AudioDevice {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return nil
	}
	n := p.getInt64Locked("audio-device-list/count")
	out := make([]AudioDevice, 0, n)
	for i := int64(0); i < n && i < 32; i++ {
		prefix := fmt.Sprintf("audio-device-list/%d", i)
		name := p.getStringLocked(prefix + "/name")
		desc := p.getStringLocked(prefix + "/description")
		if name != "" {
			if desc == "" {
				desc = name
			}
			out = append(out, AudioDevice{Name: name, Description: desc})
		}
	}
	return out
}

func (p *Player) SetAudioDevice(name string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	if name == "" {
		name = "auto"
	}
	p.setStringLocked("audio-device", name)
}

func (p *Player) Chapters() []Chapter {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return nil
	}
	n := p.getInt64Locked("chapter-list/count")
	out := make([]Chapter, 0, n)
	for i := int64(0); i < n && i < 128; i++ {
		prefix := fmt.Sprintf("chapter-list/%d", i)
		t := p.getDoubleLocked(prefix + "/time")
		title := p.getStringLocked(prefix + "/title")
		if title == "" {
			title = fmt.Sprintf("Chapter %d", i+1)
		}
		out = append(out, Chapter{Title: title, Time: t})
	}
	return out
}

func (p *Player) SetAspectRatio(ratio string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	if ratio == "" || ratio == "auto" {
		ratio = "-1"
	}
	p.setStringLocked("video-aspect-override", ratio)
}

func (p *Player) SetVideoZoom(zoom float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		if zoom < -1 {
			zoom = -1
		}
		if zoom > 2 {
			zoom = 2
		}
		p.setDoubleLocked("video-zoom", zoom)
	}
}

func (p *Player) SetVideoRotate(deg int) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		norm := ((deg % 360) + 360) % 360
		p.setInt64Locked("video-rotate", int64(norm))
	}
}

func (p *Player) SetVideoFilter(vf string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.setStringLocked("vf", vf)
	}
}

func (p *Player) ScreenshotToFile(destPath string) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.ctx == 0 {
		return errors.New("player closed")
	}
	if destPath == "" {
		return errors.New("empty screenshot path")
	}
	return p.fn.execCommand(p.ctx, "screenshot-to-file", destPath, "video")
}

func (p *Player) VideoDimensions() (w, h int64, codec string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return 0, 0, ""
	}
	return p.getInt64Locked("width"), p.getInt64Locked("height"), p.getStringLocked("video-codec")
}
