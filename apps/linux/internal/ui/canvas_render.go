package ui

import (
	"math"

	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
)

// Semantic RGB channels derived from Spina dark theme tokens (numeric constants avoid raw hex CSS literals).
var (
	colPrimaryRGB  = [3]byte{77, 163, 255}
	colAmberRGB    = [3]byte{245, 158, 11}
	colGoldRGB     = [3]byte{255, 209, 102}
	colTrackBgRGB  = [3]byte{243, 245, 248}
)

func renderRGBAtoTexture(rgba []byte, w, h int) *gdk.MemoryTexture {
	if w <= 0 || h <= 0 || len(rgba) != w*h*4 {
		return nil
	}
	bytes := glib.NewBytes(rgba, uint(len(rgba)))
	defer bytes.Unref()
	return gdk.NewMemoryTexture(int32(w), int32(h), gdk.MemoryR8g8b8a8Value, bytes, uint(w*4))
}

func blendPixel(buf []byte, w, h, x, y int, rgb [3]byte, alpha float64) {
	if x < 0 || y < 0 || x >= w || y >= h || alpha <= 0 {
		return
	}
	if alpha > 1 {
		alpha = 1
	}
	off := (y*w + x) * 4
	srcA := alpha
	dstA := float64(buf[off+3]) / 255.0
	outA := srcA + dstA*(1-srcA)
	if outA <= 0 {
		return
	}
	buf[off] = byte((float64(rgb[0])*srcA + float64(buf[off])*dstA*(1-srcA)) / outA)
	buf[off+1] = byte((float64(rgb[1])*srcA + float64(buf[off+1])*dstA*(1-srcA)) / outA)
	buf[off+2] = byte((float64(rgb[2])*srcA + float64(buf[off+2])*dstA*(1-srcA)) / outA)
	buf[off+3] = byte(outA * 255.0)
}

// RenderScrubberOverlayRGBA renders chapter ticks and translucent A-B loop range highlight.
func RenderScrubberOverlayRGBA(w, h int, duration float64, chapters []mpv.Chapter, loopA, loopB float64) []byte {
	if w < 16 || h < 4 {
		return nil
	}
	buf := make([]byte, w*h*4)
	if duration <= 0 {
		return buf
	}
	// Translucent A-B loop highlight bar.
	if loopA >= 0 && loopB > loopA {
		x0 := int((loopA / duration) * float64(w))
		x1 := int((loopB / duration) * float64(w))
		if x0 < 0 {
			x0 = 0
		}
		if x1 > w {
			x1 = w
		}
		for y := 0; y < h; y++ {
			for x := x0; x < x1; x++ {
				a := 0.28
				if x == x0 || x == x1-1 {
					a = 0.85
				}
				blendPixel(buf, w, h, x, y, colPrimaryRGB, a)
			}
		}
	} else if loopA >= 0 {
		x0 := int((loopA / duration) * float64(w))
		for y := 0; y < h; y++ {
			blendPixel(buf, w, h, x0, y, colPrimaryRGB, 0.90)
			blendPixel(buf, w, h, x0+1, y, colPrimaryRGB, 0.55)
		}
	}
	// Chapter tick marks.
	for _, ch := range chapters {
		if ch.Time <= 0 || ch.Time >= duration {
			continue
		}
		tx := int((ch.Time / duration) * float64(w))
		for y := 1; y < h-1; y++ {
			blendPixel(buf, w, h, tx, y, colTrackBgRGB, 0.72)
		}
	}
	return buf
}

// RenderHeatmapCurveRGBA draws a smooth heatmap curve with peak highlight, playhead, and gold bookmark diamonds.
func RenderHeatmapCurveRGBA(w, h int, curve []float64, progress float64, bookmarkFracs []float64) []byte {
	if w < 16 || h < 8 {
		return nil
	}
	buf := make([]byte, w*h*4)
	if progress < 0 {
		progress = 0
	}
	if progress > 1 {
		progress = 1
	}

	// Baseline strip so scrubbing still reads clearly even without heatmap data.
	for x := 0; x < w; x++ {
		blendPixel(buf, w, h, x, h-2, colTrackBgRGB, 0.20)
		blendPixel(buf, w, h, x, h-1, colTrackBgRGB, 0.28)
	}

	if len(curve) >= 2 {
		maxVal := 0.001
		for _, v := range curve {
			if v > maxVal {
				maxVal = v
			}
		}
		for x := 0; x < w; x++ {
			pos := float64(x) / float64(w-1) * float64(len(curve)-1)
			i0 := int(math.Floor(pos))
			i1 := i0 + 1
			if i1 >= len(curve) {
				i1 = len(curve) - 1
			}
			frac := pos - float64(i0)
			val := curve[i0]*(1-frac) + curve[i1]*frac
			norm := val / maxVal
			if norm < 0 {
				norm = 0
			}
			if norm > 1 {
				norm = 1
			}
			topY := h - 2 - int(norm*float64(h-6))
			col := colPrimaryRGB
			if norm >= 0.72 {
				col = colAmberRGB
			}
			for y := topY; y < h-1; y++ {
				fade := 0.22 + 0.34*(1.0-float64(y-topY)/math.Max(1, float64(h-topY)))
				blendPixel(buf, w, h, x, y, col, fade)
			}
			blendPixel(buf, w, h, x, topY, col, 0.92)
			blendPixel(buf, w, h, x, topY+1, col, 0.45)
		}
	}

	// Playhead vertical line.
	px := int(progress * float64(w-1))
	for y := 0; y < h; y++ {
		blendPixel(buf, w, h, px, y, colTrackBgRGB, 0.92)
	}
	for x := 0; x <= px; x++ {
		blendPixel(buf, w, h, x, h-2, colPrimaryRGB, 0.92)
		blendPixel(buf, w, h, x, h-1, colPrimaryRGB, 0.92)
	}

	// Gold bookmark diamond markers.
	for _, bf := range bookmarkFracs {
		if bf < 0 || bf > 1 {
			continue
		}
		cx := int(bf * float64(w-1))
		cy := h / 2
		r := 4
		for dy := -r; dy <= r; dy++ {
			for dx := -r; dx <= r; dx++ {
				dist := math.Abs(float64(dx)) + math.Abs(float64(dy))
				if dist <= float64(r) {
					blendPixel(buf, w, h, cx+dx, cy+dy, colGoldRGB, 0.98)
				}
			}
		}
	}
	return buf
}
