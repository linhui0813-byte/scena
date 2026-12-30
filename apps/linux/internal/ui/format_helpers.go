package ui

import (
	"fmt"
	"image"
	"image/color"
	_ "image/jpeg"
	_ "image/png"
	"math"
	"os"
	"strings"
	"sync"
	"time"

	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

// trFmt formats a localized string converting Apple-style %@ placeholders to Go %s.
func trFmt(key, fallback string, args ...any) string {
	tpl := state.Tr(key, fallback)
	tpl = strings.ReplaceAll(tpl, "%@", "%s")
	if len(args) == 0 {
		return tpl
	}
	return fmt.Sprintf(tpl, args...)
}

// formatRelativeTime renders a localized compact relative timestamp (e.g., "2h ago" / "2 小时前").
func formatRelativeTime(iso string, now time.Time) string {
	iso = strings.TrimSpace(iso)
	if iso == "" {
		return ""
	}
	t, err := time.Parse(time.RFC3339, iso)
	if err != nil {
		if t2, err2 := time.Parse(time.RFC3339Nano, iso); err2 == nil {
			t = t2
		} else {
			return ""
		}
	}
	d := now.Sub(t)
	if d < 0 {
		d = 0
	}
	switch {
	case d < time.Minute:
		return state.Tr("history.justNow", "Just now")
	case d < time.Hour:
		return fmt.Sprintf(state.Tr("history.minutesAgo", "%dm ago"), int(d.Minutes()))
	case d < 24*time.Hour:
		return fmt.Sprintf(state.Tr("history.hoursAgo", "%dh ago"), int(d.Hours()))
	case d < 7*24*time.Hour:
		return fmt.Sprintf(state.Tr("history.daysAgo", "%dd ago"), int(d.Hours()/24))
	default:
		return fmt.Sprintf(state.Tr("history.weeksAgo", "%dw ago"), int(d.Hours()/(24*7)))
	}
}

func clearBoxChildren(box *gtk.Box) {
	for {
		child := box.GetFirstChild()
		if child == nil {
			break
		}
		box.Remove(child)
	}
}

func clearListBoxChildren(lb *gtk.ListBox) {
	if lb == nil {
		return
	}
	for {
		row := lb.GetRowAtIndex(0)
		if row == nil {
			break
		}
		lb.Remove(&row.Widget)
	}
}

func clearFlowBoxChildren(fb *gtk.FlowBox) {
	if fb == nil {
		return
	}
	for {
		child := fb.GetChildAtIndex(0)
		if child == nil {
			break
		}
		fb.Remove(&child.Widget)
	}
}

type backdropKey struct {
	path string
	w    int
	h    int
}

type backdropEntry struct {
	bgra   []byte
	w      int
	h      int
	stride int
}

var (
	backdropMu    sync.Mutex
	backdropCache = map[backdropKey]backdropEntry{}
	backdropOrder []backdropKey
)

// imageDimensions returns (width, height) from image header without decoding full pixels.
func imageDimensions(srcPath string) (int, int, bool) {
	f, err := os.Open(srcPath)
	if err != nil {
		return 0, 0, false
	}
	defer f.Close()
	cfg, _, err := image.DecodeConfig(f)
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 {
		return 0, 0, false
	}
	return cfg.Width, cfg.Height, true
}

// makeBlurBackdropTexture creates a fast pure-Go blurred/dimmed atmospheric backdrop texture
// from a local JPEG/PNG image so inset 2:3 posters and 1:1 album covers sit over matched ambience.
func makeBlurBackdropTexture(srcPath string, targetW, targetH int) *gdk.MemoryTexture {
	if srcPath == "" || targetW < 8 || targetH < 8 {
		return nil
	}
	key := backdropKey{path: srcPath, w: targetW, h: targetH}
	backdropMu.Lock()
	cached, ok := backdropCache[key]
	backdropMu.Unlock()
	if !ok {
		f, err := os.Open(srcPath)
		if err != nil {
			return nil
		}
		img, _, decErr := image.Decode(f)
		_ = f.Close()
		if decErr != nil || img == nil {
			return nil
		}
		entry := buildBlurredBGRA(img, targetW, targetH)
		backdropMu.Lock()
		if len(backdropOrder) >= 64 {
			old := backdropOrder[0]
			backdropOrder = backdropOrder[1:]
			delete(backdropCache, old)
		}
		backdropCache[key] = entry
		backdropOrder = append(backdropOrder, key)
		backdropMu.Unlock()
		cached = entry
	}
	bytes := glib.NewBytes(cached.bgra, uint(len(cached.bgra)))
	defer bytes.Unref()
	return gdk.NewMemoryTexture(int32(cached.w), int32(cached.h), gdk.MemoryB8g8r8a8PremultipliedValue, bytes, uint(cached.stride))
}

func buildBlurredBGRA(src image.Image, tw, th int) backdropEntry {
	sb := src.Bounds()
	sw, sh := sb.Dx(), sb.Dy()
	// Center-crop source to match target aspect before downsampling.
	tAsp := float64(tw) / float64(th)
	sAsp := float64(sw) / float64(sh)
	cw, ch := sw, sh
	ox, oy := sb.Min.X, sb.Min.Y
	if sAsp > tAsp {
		cw = int(float64(sh) * tAsp)
		ox += (sw - cw) / 2
	} else {
		ch = int(float64(sw) / tAsp)
		oy += (sh - ch) / 2
	}
	if cw < 1 {
		cw = 1
	}
	if ch < 1 {
		ch = 1
	}

	grid := make([]color.NRGBA, tw*th)
	for y := 0; y < th; y++ {
		sy := oy + (y*ch)/th
		for x := 0; x < tw; x++ {
			sx := ox + (x*cw)/tw
			grid[y*tw+x] = color.NRGBAModel.Convert(src.At(sx, sy)).(color.NRGBA)
		}
	}

	// Two-pass separable box blur (radius 3) gives smooth ambient diffusion cheaply.
	tmp := make([]color.NRGBA, tw*th)
	const radius = 3
	for pass := 0; pass < 2; pass++ {
		for y := 0; y < th; y++ {
			row := y * tw
			for x := 0; x < tw; x++ {
				var sr, sg, sbSum, n int
				for dx := -radius; dx <= radius; dx++ {
					xx := x + dx
					if xx < 0 {
						xx = 0
					} else if xx >= tw {
						xx = tw - 1
					}
					c := grid[row+xx]
					sr += int(c.R)
					sg += int(c.G)
					sbSum += int(c.B)
					n++
				}
				tmp[row+x] = color.NRGBA{R: uint8(sr / n), G: uint8(sg / n), B: uint8(sbSum / n), A: 255}
			}
		}
		for y := 0; y < th; y++ {
			for x := 0; x < tw; x++ {
				var sr, sg, sbSum, n int
				for dy := -radius; dy <= radius; dy++ {
					yy := y + dy
					if yy < 0 {
						yy = 0
					} else if yy >= th {
						yy = th - 1
					}
					c := tmp[yy*tw+x]
					sr += int(c.R)
					sg += int(c.G)
					sbSum += int(c.B)
					n++
				}
				// Slightly darken and boost saturation gently so foreground artwork pops crisply.
				r := float64(sr) / float64(n) * 0.44
				g := float64(sg) / float64(n) * 0.44
				b := float64(sbSum) / float64(n) * 0.48
				grid[y*tw+x] = color.NRGBA{
					R: uint8(math.Min(255, r)),
					G: uint8(math.Min(255, g)),
					B: uint8(math.Min(255, b)),
					A: 255,
				}
			}
		}
	}

	out := make([]byte, tw*th*4)
	for i, c := range grid {
		off := i * 4
		out[off] = c.B
		out[off+1] = c.G
		out[off+2] = c.R
		out[off+3] = 255
	}
	return backdropEntry{bgra: out, w: tw, h: th, stride: tw * 4}
}

func primaryChannelHost(ch models.ChannelInfo) string {
	if len(ch.Descriptor.AllowedHosts) > 0 && ch.Descriptor.AllowedHosts[0] != "" {
		return ch.Descriptor.AllowedHosts[0]
	}
	raw := strings.TrimPrefix(strings.ToLower(ch.Descriptor.HomeURL), "https://")
	if idx := strings.IndexAny(raw, "/?#"); idx >= 0 {
		raw = raw[:idx]
	}
	return raw
}

func localizedCategoryLabel(cat string) string {
	switch strings.ToLower(cat) {
	case "international":
		return state.Tr("channels.categoryInternational", "International")
	case "cn":
		return state.Tr("channels.categoryCN", "CN")
	case "music":
		return state.Tr("channels.categoryMusic", "Listening")
	case "reading":
		return state.Tr("channels.categoryReading", "Reading")
	case "custom":
		return state.Tr("channels.categoryCustom", "Custom")
	default:
		return cat
	}
}
