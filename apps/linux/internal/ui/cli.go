package ui

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/xiaolai/scena/apps/linux/internal/cefclient"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/extplugin"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

const (
	AppVersion     = "0.1.5-linux"
	YtDlpPluginID  = "com.scenaplayer.plugin.ytdlp"
)

func cliBinaryName() string {
	if len(os.Args) > 0 && strings.TrimSpace(os.Args[0]) != "" {
		return filepath.Base(os.Args[0])
	}
	return "scena-linux"
}

// HandleHeadlessCLI handles --version, -v, --doctor, plugin list|enable|disable, and channel list|enable|disable|import|remove
// cleanly without opening a GTK window or display server. Returns (handled, exitCode).
func HandleHeadlessCLI(args []string) (bool, int) {
	if len(args) == 0 {
		return false, 0
	}
	asJSON := slices.Contains(args, "--json")
	filtered := make([]string, 0, len(args))
	for _, a := range args {
		if a != "--json" {
			filtered = append(filtered, a)
		}
	}
	if len(filtered) == 0 {
		return false, 0
	}
	switch filtered[0] {
	case "--version", "-v", "version":
		bin := cliBinaryName()
		if asJSON {
			printJSON(map[string]any{"name": bin, "version": AppVersion, "platform": "linux"})
		} else {
			fmt.Printf("%s %s (linux)\n", bin, AppVersion)
		}
		return true, 0
	case "--doctor", "doctor":
		return true, runDoctor(asJSON)
	case "--ratings":
		return true, runRatingsCLI(filtered[1:], asJSON)
	case "--library-scan":
		return true, runLibraryScanCLI(filtered[1:], asJSON)
	case "--podcasts-list":
		return true, runPodcastsListCLI(asJSON)
	case "--add-channel":
		return true, runAddChannelCLI(filtered[1:], asJSON)
	case "plugin", "plugins":
		return true, runPluginCLI(filtered[1:], asJSON)
	case "channel", "channels":
		return true, runChannelCLI(filtered[1:], asJSON)
	default:
		return false, 0
	}
}

func runDoctor(asJSON bool) int {
	cfgDir, dataDir := state.XDGDirs()
	k, kErr := coreabi.Open("", `{"platform":"linux"}`)
	coreOK := k != nil
	corePath := ""
	var abi uint32
	if k != nil {
		corePath = k.ResolvedPath()
		abi = k.ABIVersion()
		defer k.Close()
	}
	cefPath := cefclient.ResolveHelperBinary()
	ytPath := extplugin.LocateYtDlpExecutable()
	wv := cefclient.DiscoverWidevineCDM("", dataDir)
	report := map[string]any{
		"version":     AppVersion,
		"coreOK":      coreOK,
		"coreABI":     abi,
		"corePath":    corePath,
		"coreError":   errStr(kErr),
		"cefHelper":   cefPath,
		"ytDlpPlugin": ytPath,
		"widevine":    wv,
		"configDir":   cfgDir,
		"dataDir":     dataDir,
	}
	if asJSON {
		printJSON(report)
	} else {
		fmt.Printf("Scena Doctor (%s)\n  core: %v (%s)\n  cef-helper: %s\n  yt-dlp plugin: %s\n  widevine: %v (%s)\n", AppVersion, coreOK, corePath, cefPath, ytPath, wv.Found, wv.Source)
	}
	if !coreOK {
		return 1
	}
	return 0
}

func runPluginCLI(args []string, asJSON bool) int {
	return runPluginCLIWithLib(args, "", asJSON)
}

func runPluginCLIWithLib(args []string, libPath string, asJSON bool) int {
	if len(args) == 0 || args[0] == "list" {
		cfgDir, dataDir := state.XDGDirs()
		prefs := state.NewPreferencesStore(cfgDir, dataDir)
		k, err := coreabi.Open(libPath, `{"platform":"linux"}`)
		if err != nil {
			printCLIError("Rust core unavailable: "+err.Error(), asJSON)
			return 1
		}
		defer k.Close()
		cat := state.LoadChannelCatalog(k, "")
		cs := state.NewChannelsStateStore(k, cfgDir, prefs, cat.AllIDs())
		rows := make([]map[string]any, 0, len(cat.Channels)+1)
		if yt := extplugin.LocateYtDlpExecutable(); yt != "" {
			rows = append(rows, map[string]any{
				"id":      YtDlpPluginID,
				"name":    "yt-dlp",
				"kind":    "external-stdio",
				"enabled": prefs.IsPluginEnabled(YtDlpPluginID),
				"path":    yt,
			})
		}
		for _, ch := range cat.Channels {
			rows = append(rows, map[string]any{"id": ch.PluginID(), "name": ch.Name(), "kind": "webChannel", "enabled": cs.IsChannelEnabled(ch.PluginID())})
		}
		if asJSON {
			printJSON(map[string]any{"plugins": rows})
		} else {
			for _, r := range rows {
				fmt.Printf("%-42s %-14s enabled=%v\n", r["id"], r["kind"], r["enabled"])
			}
		}
		return 0
	}
	if (args[0] == "enable" || args[0] == "disable") && len(args) >= 2 {
		targetID := strings.TrimSpace(args[1])
		enabled := args[0] == "enable"
		if strings.EqualFold(targetID, YtDlpPluginID) {
			cfgDir, dataDir := state.XDGDirs()
			prefs := state.NewPreferencesStore(cfgDir, dataDir)
			if err := prefs.SetPluginEnabled(YtDlpPluginID, enabled); err != nil {
				printCLIError(err.Error(), asJSON)
				return 1
			}
			if asJSON {
				printJSON(map[string]any{"ok": true, "id": YtDlpPluginID, "enabled": enabled})
			} else {
				fmt.Printf("%s enabled=%v\n", YtDlpPluginID, enabled)
			}
			return 0
		}
		return toggleChannelCLI(targetID, enabled, asJSON)
	}
	printCLIError(fmt.Sprintf("usage: %s plugin list|enable <id>|disable <id> [--json]", cliBinaryName()), asJSON)
	return 2
}

func runChannelCLI(args []string, asJSON bool) int {
	return runChannelCLIWithLib(args, "", asJSON)
}

func runChannelCLIWithLib(args []string, libPath string, asJSON bool) int {
	if len(args) == 0 || args[0] == "list" {
		cfgDir, dataDir := state.XDGDirs()
		prefs := state.NewPreferencesStore(cfgDir, dataDir)
		k, err := coreabi.Open(libPath, `{"platform":"linux"}`)
		if err != nil {
			printCLIError("Rust core unavailable: "+err.Error(), asJSON)
			return 1
		}
		defer k.Close()
		cat := state.LoadChannelCatalog(k, "")
		cs := state.NewChannelsStateStore(k, cfgDir, prefs, cat.AllIDs())
		cat.SyncCustomChannels(cs.Snapshot().CustomChannels)
		rows := make([]map[string]any, 0, len(cat.Channels))
		for _, ch := range cat.OrderedChannels(cs.Snapshot().ChannelOrder) {
			rows = append(rows, map[string]any{
				"id":       ch.PluginID(),
				"slug":     ch.Slug,
				"name":     ch.Name(),
				"section":  ch.Section,
				"enabled":  cs.IsChannelEnabled(ch.PluginID()),
				"secret":   cs.IsChannelSecret(ch.PluginID()),
				"pinned":   cs.IsChannelPinned(ch.PluginID()),
				"isCustom": ch.IsCustom,
			})
		}
		if asJSON {
			printJSON(map[string]any{"masterEnabled": cs.MasterEnabled(), "channels": rows})
		} else {
			fmt.Printf("masterEnabled=%v (%d channels)\n", cs.MasterEnabled(), len(rows))
			for _, r := range rows {
				fmt.Printf("%-38s %-18s enabled=%v pinned=%v\n", r["id"], r["name"], r["enabled"], r["pinned"])
			}
		}
		return 0
	}
	switch args[0] {
	case "enable":
		if len(args) < 2 {
			printCLIError("missing channel id", asJSON)
			return 2
		}
		return toggleChannelCLI(args[1], true, asJSON)
	case "disable":
		if len(args) < 2 {
			printCLIError("missing channel id", asJSON)
			return 2
		}
		return toggleChannelCLI(args[1], false, asJSON)
	case "import":
		if len(args) < 2 {
			printCLIError("missing json file path", asJSON)
			return 2
		}
		return importChannelCLI(args[1], asJSON)
	case "remove":
		if len(args) < 2 {
			printCLIError("missing channel id", asJSON)
			return 2
		}
		return removeChannelCLI(args[1], asJSON)
	default:
		printCLIError(fmt.Sprintf("usage: %s channel list|enable|disable|import|remove [--json]", cliBinaryName()), asJSON)
		return 2
	}
}

func toggleChannelCLI(id string, enabled, asJSON bool) int {
	cfgDir, dataDir := state.XDGDirs()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)
	k, err := coreabi.Open("", `{"platform":"linux"}`)
	if err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	defer k.Close()
	cat := state.LoadChannelCatalog(k, "")
	cs := state.NewChannelsStateStore(k, cfgDir, prefs, cat.AllIDs())
	if err := cs.SetChannelEnabled(id, enabled); err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	_ = prefs.SetChannelEnabled(id, enabled)
	if asJSON {
		printJSON(map[string]any{"ok": true, "id": id, "enabled": enabled})
	} else {
		fmt.Printf("%s enabled=%v\n", id, enabled)
	}
	return 0
}

func importChannelCLI(path string, asJSON bool) int {
	raw, err := os.ReadFile(path)
	if err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	var desc coreabi.WebChannelDescriptor
	if err := json.Unmarshal(raw, &desc); err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	cfgDir, dataDir := state.XDGDirs()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)
	k, err := coreabi.Open("", `{"platform":"linux"}`)
	if err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	defer k.Close()
	cat := state.LoadChannelCatalog(k, "")
	cs := state.NewChannelsStateStore(k, cfgDir, prefs, cat.AllIDs())
	validated, err := cs.AddCustomChannel(desc, cat.AllIDs(), nil, nil)
	if err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	if asJSON {
		printJSON(map[string]any{"ok": true, "channel": validated})
	} else {
		fmt.Printf("Imported %s (%s)\n", validated.Name, validated.ID)
	}
	return 0
}

func removeChannelCLI(id string, asJSON bool) int {
	cfgDir, dataDir := state.XDGDirs()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)
	k, err := coreabi.Open("", `{"platform":"linux"}`)
	if err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	defer k.Close()
	cat := state.LoadChannelCatalog(k, "")
	cs := state.NewChannelsStateStore(k, cfgDir, prefs, cat.AllIDs())
	if err := cs.RemoveCustomChannel(strings.TrimSpace(id)); err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	if asJSON {
		printJSON(map[string]any{"ok": true, "removed": id})
	} else {
		fmt.Printf("Removed %s\n", id)
	}
	return 0
}

func printJSON(v any) {
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	_ = enc.Encode(v)
}

func printCLIError(msg string, asJSON bool) {
	if asJSON {
		printJSON(map[string]any{"ok": false, "error": msg})
	} else {
		fmt.Fprintln(os.Stderr, "error:", msg)
	}
}

var reChannelSlugChars = regexp.MustCompile(`[^a-z0-9]+`)

func runRatingsCLI(args []string, asJSON bool) int {
	if len(args) < 1 || strings.TrimSpace(args[0]) == "" {
		printCLIError(fmt.Sprintf("usage: %s --ratings <title> [--json]", cliBinaryName()), asJSON)
		return 2
	}
	title := strings.TrimSpace(strings.Join(args, " "))
	cfgDir, dataDir := state.XDGDirs()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)
	k, _ := coreabi.Open("", `{"platform":"linux"}`)
	var cacheHandle string
	if k != nil {
		defer k.Close()
		cacheDB := filepath.Join(dataDir, "ratings-cache.sqlite")
		if res, err := k.OpenRatingsCache(cacheDB); err == nil && res.HandleID != nil && *res.HandleID != "" {
			cacheHandle = *res.HandleID
			defer func() { _ = k.CloseRatingsCache(cacheHandle) }()
		}
	}
	svc := state.NewRatingsService(k, prefs, cacheHandle)
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	imdbHits, tmdbHits, _ := svc.SearchMatchCandidates(ctx, title, "")
	knownIMDb := ""
	if len(imdbHits) > 0 {
		knownIMDb = imdbHits[0].IMDbID
	}
	res := svc.LookupTitle(ctx, title, "", "movie", nil, knownIMDb, "", nil, nil, nil)
	if asJSON {
		printJSON(map[string]any{
			"ok":          true,
			"result":      res,
			"suggestions": append(imdbHits, tmdbHits...),
		})
	} else {
		score := "n/a"
		if res.IMDbScore != nil {
			score = fmt.Sprintf("%.1f", *res.IMDbScore)
		}
		fmt.Printf("%s | IMDb: %s (%s) | Douban: %s\n", res.Title, res.IMDbID, score, res.DoubanSearchURL)
	}
	return 0
}

func runLibraryScanCLI(args []string, asJSON bool) int {
	if len(args) < 1 || strings.TrimSpace(args[0]) == "" {
		printCLIError(fmt.Sprintf("usage: %s --library-scan <dir> [--json]", cliBinaryName()), asJSON)
		return 2
	}
	dir := strings.TrimSpace(args[0])
	st, err := os.Stat(dir)
	if err != nil || !st.IsDir() {
		printCLIError("directory not found or not a directory: "+dir, asJSON)
		return 1
	}
	cfgDir, dataDir := state.XDGDirs()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)
	k, _ := coreabi.Open("", `{"platform":"linux"}`)
	if k != nil {
		defer k.Close()
	}
	items := state.ScanLibraryFolders(k, []string{dir}, nil, prefs.Snapshot().ImdbDatabasePath)
	if asJSON {
		printJSON(map[string]any{"ok": true, "dir": dir, "count": len(items), "items": items})
	} else {
		fmt.Printf("Scanned %s: %d item(s)\n", dir, len(items))
		for _, it := range items {
			fmt.Printf("  [%s] %s (%s)\n", it.Kind, it.Title, it.Path)
		}
	}
	return 0
}

func runPodcastsListCLI(asJSON bool) int {
	cfgDir, dataDir := state.XDGDirs()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)
	store := state.NewPodcastStore(nil, prefs.PodcastsPath())
	shows := store.Shows()
	rows := make([]map[string]any, 0, len(shows))
	for _, sh := range shows {
		rows = append(rows, map[string]any{
			"id":           sh.ID,
			"title":        sh.Title,
			"author":       sh.Author,
			"feedURL":      sh.FeedURL,
			"episodeCount": len(sh.Episodes),
		})
	}
	if asJSON {
		printJSON(map[string]any{"ok": true, "count": len(rows), "shows": rows})
	} else {
		fmt.Printf("%d subscribed podcast(s)\n", len(rows))
		for _, r := range rows {
			fmt.Printf("  %-24s %-32s %v ep(s)\n", r["title"], r["feedURL"], r["episodeCount"])
		}
	}
	return 0
}

func runAddChannelCLI(args []string, asJSON bool) int {
	if len(args) < 2 || strings.TrimSpace(args[0]) == "" || strings.TrimSpace(args[1]) == "" {
		printCLIError(fmt.Sprintf("usage: %s --add-channel <name> <url> [--json]", cliBinaryName()), asJSON)
		return 2
	}
	name := strings.TrimSpace(args[0])
	rawURL := strings.TrimSpace(args[1])
	parsed, err := url.Parse(rawURL)
	if err != nil || !strings.EqualFold(parsed.Scheme, "https") || parsed.Hostname() == "" {
		printCLIError("channel URL must be a valid https:// URL", asJSON)
		return 1
	}
	host := strings.ToLower(parsed.Hostname())
	slug := strings.Trim(reChannelSlugChars.ReplaceAllString(strings.ToLower(name), "-"), "-")
	if slug == "" {
		slug = strings.Trim(reChannelSlugChars.ReplaceAllString(host, "-"), "-")
	}
	if slug == "" {
		slug = "custom"
	}
	pluginID := "com.scenaplayer.custom." + slug

	cfgDir, dataDir := state.XDGDirs()
	prefs := state.NewPreferencesStore(cfgDir, dataDir)
	k, err := coreabi.Open("", `{"platform":"linux"}`)
	if err != nil {
		printCLIError("Rust core unavailable: "+err.Error(), asJSON)
		return 1
	}
	defer k.Close()
	cat := state.LoadChannelCatalog(k, "")
	cs := state.NewChannelsStateStore(k, cfgDir, prefs, cat.AllIDs())
	desc := coreabi.WebChannelDescriptor{
		ID:           pluginID,
		Name:         name,
		HomeURL:      parsed.String(),
		AllowedHosts: []string{host},
		Category:     "custom",
	}
	validated, err := cs.AddCustomChannel(desc, cat.AllIDs(), nil, nil)
	if err != nil {
		printCLIError(err.Error(), asJSON)
		return 1
	}
	if asJSON {
		printJSON(map[string]any{"ok": true, "channel": validated})
	} else {
		fmt.Printf("Added %s (%s) -> %s\n", validated.Name, validated.ID, validated.HomeURL)
	}
	return 0
}

func errStr(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
