package ui

import (
	_ "embed"
	"os"
	"path/filepath"

	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gobject"
	"codeberg.org/puregotk/puregotk/v4/gtk"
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

func loadStylesheets() {
	display := gdk.DisplayGetDefault()
	if display == nil {
		return
	}

	// Load generated Spina token CSS if present next to binary or in workspace.
	if tokPath := locateSpinaTokensCSS(); tokPath != "" {
		if raw, err := os.ReadFile(tokPath); err == nil {
			tp := gtk.NewCssProvider()
			tp.LoadFromString(string(raw))
			gtk.StyleContextAddProviderForDisplay(display, tp, uint32(gtk.STYLE_PROVIDER_PRIORITY_APPLICATION))
			tp.Unref()
		}
	}

	ap := gtk.NewCssProvider()
	ap.LoadFromString(appCSS)
	gtk.StyleContextAddProviderForDisplay(display, ap, uint32(gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)+1)
	ap.Unref()
}

func locateSpinaTokensCSS() string {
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
			cand := filepath.Join(cur, "apps", "linux", "generated", "spina-tokens.generated.css")
			if st, err := os.Stat(cand); err == nil && !st.IsDir() {
				return cand
			}
			cand2 := filepath.Join(cur, "generated", "spina-tokens.generated.css")
			if st, err := os.Stat(cand2); err == nil && !st.IsDir() {
				return cand2
			}
			parent := filepath.Dir(cur)
			if parent == cur {
				break
			}
			cur = parent
		}
	}
	return ""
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
