package dbus

import (
	"bytes"
	"image"
	"image/color"
	"image/png"
	"strings"
	"testing"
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
}
