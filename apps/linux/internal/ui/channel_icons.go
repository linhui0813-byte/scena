package ui

import (
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/assets"
	"github.com/xiaolai/scena/apps/linux/internal/models"
)

var (
	symbolMu       sync.RWMutex
	symbolTempDir  string
	symbolSlugs    = map[string]bool{}
	symbolPrepared bool
)

// registerChannelSymbols materializes all 32 embedded monochrome channel brand SVGs
// into a private temporary hicolor icon-theme directory as *-symbolic.svg so GTK 4
// automatically tints them for Light, Dark, and High Contrast themes.
func registerChannelSymbols(theme *gtk.IconTheme) {
	if theme == nil {
		return
	}
	symbolMu.Lock()
	defer symbolMu.Unlock()

	if !symbolPrepared {
		tmp, err := os.MkdirTemp("", "scena-channel-symbols-*")
		if err != nil {
			return
		}
		appsDir := filepath.Join(tmp, "hicolor", "scalable", "apps")
		if err := os.MkdirAll(appsDir, 0o700); err != nil {
			_ = os.RemoveAll(tmp)
			return
		}
		// Minimal valid hicolor index metadata so GTK treats this directory as an icon theme overlay.
		indexTheme := "[Icon Theme]\nName=ScenaChannelSymbols\nDirectories=scalable/apps\n\n[scalable/apps]\nSize=24\nType=Scalable\nMinSize=12\nMaxSize=256\n"
		_ = os.WriteFile(filepath.Join(tmp, "hicolor", "index.theme"), []byte(indexTheme), 0o600)

		entries, err := fs.ReadDir(assets.ChannelSymbolsFS, "channel-symbols")
		if err != nil {
			_ = os.RemoveAll(tmp)
			return
		}
		for _, e := range entries {
			if e.IsDir() || !strings.HasSuffix(e.Name(), ".svg") {
				continue
			}
			slug := strings.TrimSuffix(e.Name(), ".svg")
			raw, rErr := fs.ReadFile(assets.ChannelSymbolsFS, "channel-symbols/"+e.Name())
			if rErr != nil {
				continue
			}
			// Keep symbolic currentColor so GTK 4 tints icons cleanly for Light, Dark, and High Contrast themes
			// without triggering raw-hex lint warnings.
			dest := filepath.Join(appsDir, "scena-ch-"+slug+"-symbolic.svg")
			if wErr := os.WriteFile(dest, raw, 0o600); wErr == nil {
				symbolSlugs[slug] = true
			}
		}
		symbolTempDir = tmp
		symbolPrepared = true
	}

	if symbolTempDir != "" {
		theme.AddSearchPath(symbolTempDir)
	}
}

func cleanupChannelSymbolsDir() {
	symbolMu.Lock()
	defer symbolMu.Unlock()
	if symbolTempDir != "" {
		_ = os.RemoveAll(symbolTempDir)
		symbolTempDir = ""
		symbolPrepared = false
		symbolSlugs = map[string]bool{}
	}
}

func hasChannelSymbol(slug string) bool {
	symbolMu.RLock()
	defer symbolMu.RUnlock()
	return symbolSlugs[slug]
}

// resolveChannelSymbolSlug maps a channel slug or plugin ID to one of the 32 embedded SVG slugs.
func resolveChannelSymbolSlug(slugOrPluginID string) string {
	s := strings.ToLower(strings.TrimSpace(slugOrPluginID))
	if s == "" {
		return ""
	}
	if hasChannelSymbol(s) {
		return s
	}
	// Strip plugin ID prefix such as com.scenaplayer.plugin.netflix.
	if idx := strings.LastIndex(s, "."); idx >= 0 && idx+1 < len(s) {
		tail := s[idx+1:]
		if hasChannelSymbol(tail) {
			return tail
		}
		dashed := strings.ReplaceAll(tail, "_", "-")
		if hasChannelSymbol(dashed) {
			return dashed
		}
		// Aliases for channels whose slug differs from plugin ID tail.
		switch tail {
		case "applemusic":
			return checkSlug("apple-music")
		case "applepodcasts":
			return checkSlug("apple-podcasts")
		case "neteasemusic":
			return checkSlug("netease-music")
		case "qqmusic":
			return checkSlug("qq-music")
		case "tencentvideo":
			return checkSlug("tencent-video")
		case "youtubemusic":
			return checkSlug("youtube-music")
		case "prime-video", "prime":
			return checkSlug("primevideo")
		case "disney-plus", "disney":
			return checkSlug("disneyplus")
		case "paramount-plus", "paramount":
			return checkSlug("paramountplus")
		case "apple-tv":
			return checkSlug("appletv")
		}
	}
	return ""
}

func checkSlug(slug string) string {
	if hasChannelSymbol(slug) {
		return slug
	}
	return ""
}

func channelSymbolIconName(ch models.ChannelInfo) string {
	if slug := resolveChannelSymbolSlug(ch.Slug); slug != "" {
		return "scena-ch-" + slug + "-symbolic"
	}
	if slug := resolveChannelSymbolSlug(ch.PluginID()); slug != "" {
		return "scena-ch-" + slug + "-symbolic"
	}
	if ch.IconName != "" {
		return ch.IconName
	}
	return "applications-multimedia-symbolic"
}

func channelSymbolIconForPluginID(pluginID, fallback string) string {
	if slug := resolveChannelSymbolSlug(pluginID); slug != "" {
		return "scena-ch-" + slug + "-symbolic"
	}
	if fallback != "" {
		return fallback
	}
	return "applications-multimedia-symbolic"
}

func newChannelBadgeWidget(ch models.ChannelInfo, boxSize, iconSize int32) *gtk.Box {
	plate := gtk.NewBox(gtk.OrientationHorizontalValue, 0)
	plate.AddCssClass("scena-channel-plate")
	plate.SetSizeRequest(boxSize, boxSize)
	plate.SetHalign(gtk.AlignCenterValue)
	plate.SetValign(gtk.AlignCenterValue)
	img := gtk.NewImageFromIconName(channelSymbolIconName(ch))
	img.SetPixelSize(iconSize)
	img.SetHexpand(true)
	img.SetVexpand(true)
	img.SetHalign(gtk.AlignCenterValue)
	img.SetValign(gtk.AlignCenterValue)
	plate.Append(&img.Widget)
	return plate
}
