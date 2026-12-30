package ui

import (
	_ "embed"
	"os"
	"path/filepath"

	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gobject"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux"
	"github.com/xiaolai/scena/apps/linux/generated"
)

//go:embed app.css
var appCSS string

// GNOME spacing rhythm aligned with Spina layout tokens.
const (
	SpaceXS = 4
	SpaceSM = 8
	SpaceMD = 12
	SpaceLG = 18
	SpaceXL = 24

	WindowDefaultWidth  = 1280
	WindowDefaultHeight = 800
	WindowMinWidth      = 420
	WindowMinHeight     = 480
	BreakpointWidthSP   = 760
)

// SpinaSpacePx returns a Spina-generated spacing token in pixels, falling back when absent.
func SpinaSpacePx(key string, fallback int32) int32 {
	if v, ok := generated.SpacePx[key]; ok && v > 0 {
		return int32(v)
	}
	return fallback
}

// SpinaMotionMs returns a Spina-generated motion duration in milliseconds, falling back when absent.
func SpinaMotionMs(key string, fallback uint32) uint32 {
	if v, ok := generated.MotionMs[key]; ok && v > 0 {
		return uint32(v)
	}
	return fallback
}

func loadStylesheets() {
	display := gdk.DisplayGetDefault()
	if display == nil {
		return
	}

	// Load embedded Spina token CSS (@define-color rules only, zero :root/-- variables).
	if linux.SpinaTokensCSS != "" {
		tp := gtk.NewCssProvider()
		tp.LoadFromString(linux.SpinaTokensCSS)
		gtk.StyleContextAddProviderForDisplay(display, tp, uint32(gtk.STYLE_PROVIDER_PRIORITY_APPLICATION))
		tp.Unref()
	}

	ap := gtk.NewCssProvider()
	ap.LoadFromString(appCSS)
	gtk.StyleContextAddProviderForDisplay(display, ap, uint32(gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)+1)
	ap.Unref()
}

func registerIconSearchPath() {
	display := gdk.DisplayGetDefault()
	if display == nil {
		return
	}
	theme := gtk.IconThemeGetForDisplay(display)
	if theme == nil {
		return
	}
	// Register all 32 embedded monochrome channel brand SVGs as *-symbolic.svg icons.
	registerChannelSymbols(theme)
	// Arch/Omarchy hosts occasionally set an uninstalled icon-theme name (missing index.theme),
	// causing GTK to miss standard Freedesktop symbolic icons. Only fall back to Adwaita when broken.
	if !theme.HasIcon("preferences-system-symbolic") || !theme.HasIcon("applications-multimedia-symbolic") {
		if _, err := os.Stat("/usr/share/icons/Adwaita/index.theme"); err == nil {
			if settings := gtk.SettingsGetDefault(); settings != nil {
				v := gobject.Value{}
				v.Init(gobject.TypeStringVal)
				v.SetString("Adwaita")
				settings.SetProperty("gtk-icon-theme-name", &v)
				v.Unset()
			}
		}
	}
	roots := make([]string, 0, 2)
	if exe, err := os.Executable(); err == nil {
		roots = append(roots, filepath.Dir(exe))
	}
	if wd, err := os.Getwd(); err == nil {
		roots = append(roots, wd)
	}
	for _, start := range roots {
		cur := start
		for i := 0; i < 6; i++ {
			cand := filepath.Join(cur, "apps", "linux", "assets", "icons")
			if st, err := os.Stat(cand); err == nil && st.IsDir() {
				theme.AddSearchPath(cand)
				return
			}
			parent := filepath.Dir(cur)
			if parent == cur {
				break
			}
			cur = parent
		}
	}
}
