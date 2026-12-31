package dbus

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"strings"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"github.com/xiaolai/scena/apps/linux/assets"
)

func TestDefaultSNIPixmaps(t *testing.T) {
	pixmaps := defaultSNIPixmaps()
	if len(pixmaps) != 3 {
		t.Fatalf("expected 3 embedded SNI symbolic pixmaps (22, 24, 32), got %d", len(pixmaps))
	}

	wantSizes := []int32{22, 24, 32}
	for i, pm := range pixmaps {
		want := wantSizes[i]
		if pm.Width != want || pm.Height != want {
			t.Fatalf("pixmap[%d] dimensions = %dx%d, want %dx%d", i, pm.Width, pm.Height, want, want)
		}
		wantLen := int(pm.Width) * int(pm.Height) * 4
		if len(pm.Pixels) != wantLen {
			t.Fatalf("pixmap[%d] byte length = %d, want %d", i, len(pm.Pixels), wantLen)
		}
		if pm.Pixels[0] != 0 {
			t.Fatalf("pixmap[%d] top-left corner alpha = %d, want 0", i, pm.Pixels[0])
		}

		var hasOpaque, hasTransparent bool
		for off := 0; off < len(pm.Pixels); off += 4 {
			a, r, g, b := pm.Pixels[off], pm.Pixels[off+1], pm.Pixels[off+2], pm.Pixels[off+3]
			if a == 255 {
				hasOpaque = true
			}
			if a == 0 {
				hasTransparent = true
			}
			if a > 0 && (r != 255 || g != 255 || b != 255) {
				t.Fatalf("pixmap[%d] visible pixel expected pure white #FFFFFF, got (%d,%d,%d)", i, r, g, b)
			}
		}
		if !hasOpaque {
			t.Fatalf("pixmap[%d] (%dx%d) has no opaque pixels (alpha=255)", i, pm.Width, pm.Height)
		}
		if !hasTransparent {
			t.Fatalf("pixmap[%d] (%dx%d) has no transparent pixels (alpha=0)", i, pm.Width, pm.Height)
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
	cycle1, err := sliceSNIReelFrames(assets.ScenaReelFramesPNG)
	if err != nil {
		t.Fatalf("sliceSNIReelFrames(cycle1) failed: %v", err)
	}
	cycle2, err := sliceSNIReelFrames(assets.ScenaTrayShimmerFramesPNG)
	if err != nil {
		t.Fatalf("sliceSNIReelFrames(cycle2) failed: %v", err)
	}
	if !bytes.Equal(cycle1[0][0].Pixels, cycle2[0][0].Pixels) {
		t.Fatal("expected frame 0 of Cycle 1 and Cycle 2 to match (B1 Solid Crisp)")
	}

	for name, frames := range map[string][][]sniPixmap{
		"build_echo":    cycle1,
		"depth_shimmer": cycle2,
	} {
		if len(frames) != sniReelFrameCount {
			t.Fatalf("%s: got %d frames, want %d", name, len(frames), sniReelFrameCount)
		}
		distinct := make(map[string]struct{})
		for i, group := range frames {
			if len(group) != 1 {
				t.Fatalf("%s frame[%d] expected 1 pixmap, got %d", name, i, len(group))
			}
			pm := group[0]
			if pm.Width != sniReelFrameSize || pm.Height != sniReelFrameSize {
				t.Fatalf("%s frame[%d] dims = %dx%d, want %dx%d", name, i, pm.Width, pm.Height, sniReelFrameSize, sniReelFrameSize)
			}
			if len(pm.Pixels) != sniReelFrameSize*sniReelFrameSize*4 {
				t.Fatalf("%s frame[%d] byte len = %d", name, i, len(pm.Pixels))
			}
			if pm.Pixels[0] != 0 {
				t.Fatalf("%s frame[%d] top-left corner alpha = %d, want 0 (transparent background)", name, i, pm.Pixels[0])
			}
			hasBarAlpha := false
			for off := 0; off < len(pm.Pixels); off += 4 {
				a, r, g, b := pm.Pixels[off], pm.Pixels[off+1], pm.Pixels[off+2], pm.Pixels[off+3]
				if a > 0 {
					hasBarAlpha = true
					if r != 255 || g != 255 || b != 255 {
						t.Fatalf("%s frame[%d] visible pixel must be pure white #FFFFFF, got (%d,%d,%d)", name, i, r, g, b)
					}
				}
			}
			if !hasBarAlpha {
				t.Fatalf("%s frame[%d] has no visible bar pixels", name, i)
			}
			distinct[string(pm.Pixels)] = struct{}{}
		}
		if len(distinct) < 8 {
			t.Fatalf("%s: expected >= 8 distinct frames across 24-frame cycle, got %d", name, len(distinct))
		}
	}
}

func TestSNIAnimationToggleAndClose(t *testing.T) {
	s := &SNIService{
		animStyle:    "build_echo",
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
		first := s.reelFrames
		s.mu.Unlock()
		if f > 0 && len(pm) == 1 && len(first) > 0 && !bytes.Equal(pm[0].Pixels, first[0][0].Pixels) {
			advanced = true
			break
		}
		time.Sleep(5 * time.Millisecond)
	}
	if !advanced {
		t.Fatal("expected SNI animation loop to advance frameIndex and IconPixmap past frame 0")
	}

	// Switch live to depth_shimmer while playing.
	s.SetAnimationStyle("depth_shimmer")
	if !s.IsAnimating() || s.AnimationStyle() != "depth_shimmer" {
		t.Fatalf("expected depth_shimmer animating, got animating=%v style=%q", s.IsAnimating(), s.AnimationStyle())
	}

	s.SetAnimationStyle("off")
	if s.IsAnimating() {
		t.Fatal("expected SNI animation stopped when style == off")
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

func TestSNIMenuOpenFileAndRecentsSubmenu(t *testing.T) {
	var openedFile bool
	var openedRecent string
	s := &SNIService{
		done: make(chan struct{}),
		cb: SNICallbacks{
			OnOpenFile:   func() { openedFile = true },
			OnOpenRecent: func(id string) { openedRecent = id },
		},
	}
	s.SetRecents([]SNIRecentItem{
		{ID: "r1", Title: "First Film", ResumeTarget: "/a.mp4"},
		{ID: "r2", Title: "Second Film", ResumeTarget: "/b.mp4"},
		{ID: "r3", Title: "Third Film", ResumeTarget: "/c.mp4"},
		{ID: "r4", Title: "Fourth Film", ResumeTarget: "/d.mp4"},
		{ID: "r5", Title: "Fifth Film", ResumeTarget: "/e.mp4"},
		{ID: "r6", Title: "Sixth Overflow", ResumeTarget: "/f.mp4"},
	})
	m := dbusMenu{s: s}
	_, root, err := m.GetLayout(0, -1, nil)
	if err != nil {
		t.Fatalf("GetLayout(0): %v", err)
	}
	var foundOpenFile, foundRecents bool
	for _, ch := range root.Children {
		item, ok := ch.Value().(menuLayout)
		if !ok {
			continue
		}
		if item.ID == sniMenuIDOpenFile {
			foundOpenFile = true
		}
		if item.ID == sniMenuIDRecentsMenu {
			foundRecents = true
			if len(item.Children) != 5 {
				t.Fatalf("expected Recents submenu capped to 5 inline items, got %d", len(item.Children))
			}
		}
	}
	if !foundOpenFile {
		t.Fatal("expected Open File menu item in root dbusmenu layout")
	}
	if !foundRecents {
		t.Fatal("expected Recents submenu in root dbusmenu layout")
	}

	_, sub, err := m.GetLayout(sniMenuIDRecentsMenu, -1, nil)
	if err != nil {
		t.Fatalf("GetLayout(recents): %v", err)
	}
	if len(sub.Children) != 5 {
		t.Fatalf("expected 5 Recents children, got %d", len(sub.Children))
	}
	first := sub.Children[0].Value().(menuLayout)
	if first.ID != sniMenuIDRecentsBase || first.Props["label"].Value().(string) != "First Film" {
		t.Fatalf("unexpected first recent item: %+v", first)
	}

	_ = m.Event(sniMenuIDOpenFile, "clicked", dbus.MakeVariant(""), 0)
	if !openedFile {
		t.Fatal("expected OnOpenFile callback invoked")
	}
	_ = m.Event(sniMenuIDRecentsBase+1, "clicked", dbus.MakeVariant(""), 0)
	if openedRecent != "r2" {
		t.Fatalf("expected OnOpenRecent(r2), got %q", openedRecent)
	}
}
