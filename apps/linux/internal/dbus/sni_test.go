package dbus

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"strings"
	"testing"
	"time"

	"github.com/xiaolai/scena/apps/linux/assets"
)

func TestDefaultSNIPixmaps(t *testing.T) {
	pixmaps := defaultSNIPixmaps()
	if len(pixmaps) != 3 {
		t.Fatalf("expected 3 embedded SNI pixmaps (24, 32, 48), got %d", len(pixmaps))
	}

	wantSizes := []int32{24, 32, 48}
	for i, pm := range pixmaps {
		want := wantSizes[i]
		if pm.Width != want || pm.Height != want {
			t.Fatalf("pixmap[%d] dimensions = %dx%d, want %dx%d", i, pm.Width, pm.Height, want, want)
		}
		wantLen := int(pm.Width) * int(pm.Height) * 4
		if len(pm.Pixels) != wantLen {
			t.Fatalf("pixmap[%d] byte length = %d, want %d", i, len(pm.Pixels), wantLen)
		}

		colors := make(map[uint32]struct{})
		var hasOpaque, hasTransparent bool
		for off := 0; off < len(pm.Pixels); off += 4 {
			a, r, g, b := pm.Pixels[off], pm.Pixels[off+1], pm.Pixels[off+2], pm.Pixels[off+3]
			if a == 255 {
				hasOpaque = true
			}
			if a == 0 {
				hasTransparent = true
			}
			if a > 0 {
				rgb := uint32(r)<<16 | uint32(g)<<8 | uint32(b)
				colors[rgb] = struct{}{}
			}
		}
		if !hasOpaque {
			t.Fatalf("pixmap[%d] (%dx%d) has no opaque pixels (alpha=255)", i, pm.Width, pm.Height)
		}
		if !hasTransparent {
			t.Fatalf("pixmap[%d] (%dx%d) has no transparent pixels (alpha=0)", i, pm.Width, pm.Height)
		}
		if len(colors) < 2 {
			t.Fatalf("pixmap[%d] (%dx%d) has uniform pixel colors (%d distinct)", i, pm.Width, pm.Height, len(colors))
		}
	}
}

func TestDecodeSNIPixmapARGB32ByteOrder(t *testing.T) {
	img := image.NewNRGBA(image.Rect(0, 0, 2, 1))
	img.SetNRGBA(0, 0, color.NRGBA{R: 0x12, G: 0x34, B: 0x56, A: 0x80})
	img.SetNRGBA(1, 0, color.NRGBA{R: 0xFF, G: 0x00, B: 0xAA, A: 0xFF})

	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("png.Encode: %v", err)
	}
	pm, err := decodeSNIPixmap(buf.Bytes())
	if err != nil {
		t.Fatalf("decodeSNIPixmap: %v", err)
	}
	want := []byte{0x80, 0x12, 0x34, 0x56, 0xFF, 0xFF, 0x00, 0xAA}
	if pm.Width != 2 || pm.Height != 1 || !bytes.Equal(pm.Pixels, want) {
		t.Fatalf("got %dx%d %x, want 2x1 %x", pm.Width, pm.Height, pm.Pixels, want)
	}
}

func TestSNIIconPayloadAndIntrospection(t *testing.T) {
	iconName, pixmaps := sniIconPayload()
	if len(pixmaps) == 0 {
		t.Fatal("expected non-empty IconPixmap slice")
	}
	if iconName != "" {
		t.Fatalf("expected empty IconName when IconPixmap is present, got %q", iconName)
	}
	if !strings.Contains(sniIntrospectXML, `<property name="IconPixmap" type="a(iiay)" access="read"/>`) {
		t.Fatal("sniIntrospectXML missing IconPixmap a(iiay) property declaration")
	}
	if !strings.Contains(sniIntrospectXML, `<signal name="NewIcon"/>`) {
		t.Fatal("sniIntrospectXML missing NewIcon signal declaration")
	}
}

func TestSliceSNIReelFrames(t *testing.T) {
	frames, err := sliceSNIReelFrames(assets.ScenaReelFramesPNG)
	if err != nil {
		t.Fatalf("sliceSNIReelFrames failed: %v", err)
	}
	if len(frames) != sniReelFrameCount {
		t.Fatalf("got %d frames, want %d", len(frames), sniReelFrameCount)
	}
	for i, group := range frames {
		if len(group) != 1 {
			t.Fatalf("frame[%d] expected 1 pixmap, got %d", i, len(group))
		}
		pm := group[0]
		if pm.Width != sniReelFrameSize || pm.Height != sniReelFrameSize {
			t.Fatalf("frame[%d] dims = %dx%d, want %dx%d", i, pm.Width, pm.Height, sniReelFrameSize, sniReelFrameSize)
		}
		if len(pm.Pixels) != sniReelFrameSize*sniReelFrameSize*4 {
			t.Fatalf("frame[%d] byte len = %d", i, len(pm.Pixels))
		}
		if pm.Pixels[0] != 0 {
			t.Fatalf("frame[%d] top-left corner alpha = %d, want 0", i, pm.Pixels[0])
		}
		centerAlpha := pm.Pixels[((sniReelFrameSize/2)*sniReelFrameSize+(sniReelFrameSize/2))*4]
		if centerAlpha != 255 {
			t.Fatalf("frame[%d] center alpha = %d, want 255", i, centerAlpha)
		}
	}
	for _, idx := range []int{6, 12, 18} {
		if bytes.Equal(frames[0][0].Pixels, frames[idx][0].Pixels) {
			t.Fatalf("frame[%d] identical to frame[0]", idx)
		}
	}
}

func TestSNIAnimationToggleAndClose(t *testing.T) {
	s := &SNIService{
		animEnabled:  true,
		animInterval: 10 * time.Millisecond,
		done:         make(chan struct{}),
	}
	if s.IsRegistered() {
		t.Fatal("expected unregistered SNIService to report IsRegistered() == false")
	}
	s.SetPlaying(true)
	if !s.IsAnimating() {
		t.Fatal("expected SNI animation active when playing && enabled")
	}
	// Verify animation ticker actually advances frames beyond frame 0.
	deadline := time.Now().Add(400 * time.Millisecond)
	advanced := false
	for time.Now().Before(deadline) {
		s.mu.Lock()
		f := s.animFrame
		pm := s.iconPixmap
		s.mu.Unlock()
		if f > 0 && len(pm) == 1 && !bytes.Equal(pm[0].Pixels, s.reelFrames[0][0].Pixels) {
			advanced = true
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if !advanced {
		t.Fatal("expected SNI animation loop to advance frameIndex and IconPixmap past frame 0")
	}

	s.SetAnimationEnabled(false)
	if s.IsAnimating() {
		t.Fatal("expected SNI animation stopped when disabled")
	}
	// Stopping must restore static defaultSNIPixmaps().
	wantStatic := defaultSNIPixmaps()
	s.mu.Lock()
	gotStatic := s.iconPixmap
	s.mu.Unlock()
	if len(gotStatic) != len(wantStatic) || !bytes.Equal(gotStatic[0].Pixels, wantStatic[0].Pixels) {
		t.Fatal("expected stopping SNI animation to restore defaultSNIPixmaps()")
	}

	s.SetAnimationEnabled(true)
	if !s.IsAnimating() {
		t.Fatal("expected SNI animation restarted when re-enabled while playing")
	}
	s.SetPlaying(false)
	if s.IsAnimating() {
		t.Fatal("expected SNI animation stopped when paused/stopped")
	}
	s.SetPlaying(true)
	s.Close()
	if s.IsAnimating() {
		t.Fatal("expected SNI animation stopped after Close()")
	}
}
