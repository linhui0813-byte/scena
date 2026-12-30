package mpv

import (
	"errors"
	"fmt"
)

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
