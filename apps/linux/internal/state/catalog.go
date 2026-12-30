package state

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
)

const (
	NetflixPluginID    = "com.scenaplayer.plugin.netflix"
	PrimeVideoPluginID = "com.scenaplayer.plugin.primevideo"
)

// ChannelCatalog loads built-in channels (Netflix, Prime Video) plus all 29 shared
// plugins/streaming/channels/*/plugin.json manifests validated through Rust core.
type ChannelCatalog struct {
	Channels           []models.ChannelInfo
	LoadErrors         []string
	PluginsDir         string
	DefaultProfileUUID string
	SecretProfileUUID  string
}

// LocatePluginsDirectory finds plugins/streaming/channels relative to the executable, working directory,
// or user XDG data directory ($XDG_DATA_HOME/scena/Plugins, fallback ~/.local/share/scena/Plugins).
func LocatePluginsDirectory() string {
	if env := os.Getenv("SCENA_PLUGINS_DIR"); env != "" {
		cand := filepath.Join(env, "streaming", "channels")
		if st, err := os.Stat(cand); err == nil && st.IsDir() {
			return cand
		}
		if st, err := os.Stat(env); err == nil && st.IsDir() {
			return env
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
		for i := 0; i < 7; i++ {
			cand := filepath.Join(cur, "plugins", "streaming", "channels")
			if st, err := os.Stat(cand); err == nil && st.IsDir() {
				return cand
			}
			parent := filepath.Dir(cur)
			if parent == cur {
				break
			}
			cur = parent
		}
	}
	// Fallback: user-installed streaming plugins directory ($XDG_DATA_HOME/scena/Plugins).
	_, dataDir := XDGDirs()
	for _, cand := range []string{
		filepath.Join(dataDir, "Plugins", "streaming", "channels"),
		filepath.Join(dataDir, "Plugins"),
	} {
		if st, err := os.Stat(cand); err == nil && st.IsDir() {
			return cand
		}
	}
	return ""
}

// LoadChannelCatalog validates built-in + 29 shared plugins through Rust core (fail-closed if core missing).
func LoadChannelCatalog(kernel *coreabi.Kernel, explicitDir string) *ChannelCatalog {
	defUUID, secUUID := ResolveSharedProfileUUIDs(kernel)
	cat := &ChannelCatalog{
		Channels:           []models.ChannelInfo{},
		LoadErrors:         []string{},
		DefaultProfileUUID: defUUID,
		SecretProfileUUID:  secUUID,
	}
	if kernel == nil {
		cat.LoadErrors = append(cat.LoadErrors, "Rust core kernel unavailable; refusing to load unvalidated channel manifests.")
		return cat
	}

	registerBuiltIn := func(desc coreabi.WebChannelDescriptor, slug, summary string) {
		validated, err := kernel.ValidateDescriptor(desc)
		if err != nil {
			cat.LoadErrors = append(cat.LoadErrors, fmt.Sprintf("built-in %s invalid: %v", slug, err))
			return
		}
		uuid, err := kernel.DeterministicUUID(validated.ID)
		if err != nil {
			cat.LoadErrors = append(cat.LoadErrors, fmt.Sprintf("built-in %s uuid: %v", slug, err))
			return
		}
		drm := true
		mediaKind := "movie_or_tv"
		aspect := "poster"
		if validated.RecentlyEnjoyed != nil {
			drm = validated.RecentlyEnjoyed.DrmProtected
			if validated.RecentlyEnjoyed.MediaKind != "" {
				mediaKind = validated.RecentlyEnjoyed.MediaKind
			}
			if validated.RecentlyEnjoyed.CoverAspect != "" {
				aspect = validated.RecentlyEnjoyed.CoverAspect
			}
		}
		cat.Channels = append(cat.Channels, models.ChannelInfo{
			Slug:          slug,
			Summary:       summary,
			DataStoreUUID: uuid,
			IsBuiltIn:     true,
			Section:       models.SectionWatching,
			Category:      "international",
			MediaKind:     mediaKind,
			CoverAspect:   aspect,
			DrmProtected:  drm,
			IconName:      "video-x-generic-symbolic",
			Descriptor:    validated,
		})
	}

	registerBuiltIn(buildNetflixDescriptor(), "netflix", "Built-in cinema streaming channel (isolated CEF + Widevine L3 runtime).")
	registerBuiltIn(buildPrimeVideoDescriptor(), "primevideo", "Built-in cinema streaming channel with regional Amazon presets.")

	dir := explicitDir
	if dir == "" {
		dir = LocatePluginsDirectory()
	}
	cat.PluginsDir = dir
	if dir == "" {
		cat.LoadErrors = append(cat.LoadErrors, "Bundled plugins/streaming/channels directory was not found.")
		return cat
	}

	entries, err := os.ReadDir(dir)
	if err != nil {
		cat.LoadErrors = append(cat.LoadErrors, fmt.Sprintf("Failed to read plugins dir: %v", err))
		return cat
	}
	sort.Slice(entries, func(i, j int) bool {
		return strings.ToLower(entries[i].Name()) < strings.ToLower(entries[j].Name())
	})

	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		slug := e.Name()
		manifestPath := filepath.Join(dir, slug, "plugin.json")
		raw, err := os.ReadFile(manifestPath)
		if err != nil {
			continue
		}
		var meta struct {
			Summary string `json:"summary"`
		}
		_ = json.Unmarshal(raw, &meta)

		desc, err := kernel.ValidateManifestJSON(raw)
		if err != nil {
			cat.LoadErrors = append(cat.LoadErrors, fmt.Sprintf("Channel %q failed Rust validation: %v", slug, err))
			continue
		}
		uuid, err := kernel.DeterministicUUID(desc.ID)
		if err != nil {
			cat.LoadErrors = append(cat.LoadErrors, fmt.Sprintf("Channel %q UUID failed: %v", slug, err))
			continue
		}
		category := resolveCategory(desc)
		section := resolveSection(category)
		mediaKind := "video"
		aspect := "landscape"
		drm := false
		if section == models.SectionReading {
			mediaKind = "book"
			aspect = "poster"
		} else if section == models.SectionListening {
			mediaKind = "music"
			aspect = "square"
		}
		if desc.RecentlyEnjoyed != nil {
			drm = desc.RecentlyEnjoyed.DrmProtected
			if desc.RecentlyEnjoyed.MediaKind != "" {
				mediaKind = desc.RecentlyEnjoyed.MediaKind
			}
			if desc.RecentlyEnjoyed.CoverAspect != "" {
				aspect = desc.RecentlyEnjoyed.CoverAspect
			}
		}
		cat.Channels = append(cat.Channels, models.ChannelInfo{
			Slug:          slug,
			Summary:       meta.Summary,
			DataStoreUUID: uuid,
			ManifestPath:  manifestPath,
			IsBuiltIn:     false,
			Section:       section,
			Category:      category,
			MediaKind:     mediaKind,
			CoverAspect:   aspect,
			DrmProtected:  drm,
			IconName:      resolveIconName(section, slug),
			Descriptor:    desc,
		})
	}
	return cat
}

func (c *ChannelCatalog) FindBySlug(slug string) *models.ChannelInfo {
	for i := range c.Channels {
		if strings.EqualFold(c.Channels[i].Slug, slug) {
			return &c.Channels[i]
		}
	}
	return nil
}

func (c *ChannelCatalog) FindByPluginID(id string) *models.ChannelInfo {
	for i := range c.Channels {
		if strings.EqualFold(c.Channels[i].Descriptor.ID, id) {
			return &c.Channels[i]
		}
	}
	return nil
}

// AllIDs returns every loaded channel plugin ID in catalog order.
func (c *ChannelCatalog) AllIDs() []string {
	out := make([]string, len(c.Channels))
	for i, ch := range c.Channels {
		out[i] = ch.PluginID()
	}
	return out
}

// SyncCustomChannels appends user-added custom channels from channels-state.json into the catalog.
func (c *ChannelCatalog) SyncCustomChannels(custom []coreabi.WebChannelDescriptor) {
	kept := make([]models.ChannelInfo, 0, len(c.Channels)+len(custom))
	existingIDs := map[string]bool{}
	for _, ch := range c.Channels {
		if !ch.IsCustom {
			kept = append(kept, ch)
			existingIDs[strings.ToLower(ch.PluginID())] = true
		}
	}
	for _, desc := range custom {
		if existingIDs[strings.ToLower(desc.ID)] {
			continue
		}
		cat := resolveCategory(desc)
		sec := resolveSection(cat)
		slug := strings.TrimPrefix(strings.ToLower(desc.ID), "com.scenaplayer.plugin.")
		slug = strings.ReplaceAll(slug, ".", "-")
		uuid := desc.IsolatedDataStoreID
		if uuid == "" {
			uuid = DeterministicProfileUUID(desc.ID)
		}
		kept = append(kept, models.ChannelInfo{
			Slug:          slug,
			Summary:       "Custom web channel",
			DataStoreUUID: uuid,
			IsCustom:      true,
			Section:       sec,
			Category:      "custom",
			MediaKind:     "video",
			CoverAspect:   "landscape",
			IconName:      resolveIconName(sec, slug),
			Descriptor:    desc,
		})
	}
	c.Channels = kept
}

// OrderedChannels sorts channels respecting persisted channelOrder with unmentioned items preserving catalog order.
func (c *ChannelCatalog) OrderedChannels(order []string) []models.ChannelInfo {
	if len(order) == 0 {
		return append([]models.ChannelInfo(nil), c.Channels...)
	}
	rank := make(map[string]int, len(order))
	for i, id := range order {
		rank[strings.ToLower(id)] = i
	}
	out := append([]models.ChannelInfo(nil), c.Channels...)
	sort.SliceStable(out, func(i, j int) bool {
		ri, oki := rank[strings.ToLower(out[i].PluginID())]
		rj, okj := rank[strings.ToLower(out[j].PluginID())]
		if oki && okj {
			return ri < rj
		}
		return oki && !okj
	})
	return out
}

// OwnedNonSharedHosts returns strictly channel-owned non-shared hosts suitable for host-scoped
// Clear Session and cross-plugin routing (mirrors Rust core primary_link_hosts / EXCLUDED_PRIMARY_LINK_HOSTS).
// Also excludes shared commerce parents (e.g. amazon.* / www.amazon.*) and broader sibling parents
// (e.g. youtube.com when homeURL is music.youtube.com) so Clear Session never wipes sibling logins.
func OwnedNonSharedHosts(ch models.ChannelInfo, activeRegionID string) []string {
	stripWWW := func(h string) string {
		if len(h) > 4 && strings.HasPrefix(h, "www.") {
			return h[4:]
		}
		return h
	}
	isSharedCommerceOrParent := func(h string) bool {
		stripped := stripWWW(h)
		if isSharedAuthHost(h) || isExcludedSharedHost(h) || isExcludedSharedHost(stripped) {
			return true
		}
		if strings.HasPrefix(stripped, "amazon.") || strings.Contains(stripped, ".amazon.") {
			return true
		}
		return hasAuthSubdomainPrefix(h)
	}
	var homeHosts []string
	if h := extractURLHost(ch.Descriptor.HomeURL); h != "" {
		homeHosts = append(homeHosts, stripWWW(h))
	}
	candidates := []string{ch.Descriptor.HomeURL}
	for _, r := range ch.Descriptor.RegionPresets {
		if activeRegionID == "" || r.ID == activeRegionID {
			candidates = append(candidates, r.HomeURL)
			if h := extractURLHost(r.HomeURL); h != "" {
				homeHosts = append(homeHosts, stripWWW(h))
			}
		}
	}
	isStrictParentOfHome := func(candidate string) bool {
		norm := stripWWW(candidate)
		for _, hh := range homeHosts {
			if norm != hh && strings.HasSuffix(hh, "."+norm) {
				return true
			}
		}
		return false
	}
	seen := map[string]bool{}
	var out []string
	add := func(raw string) {
		h := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(raw), "."))
		if h == "" || isSharedCommerceOrParent(h) || isStrictParentOfHome(h) {
			return
		}
		if !seen[h] {
			seen[h] = true
			out = append(out, h)
		}
	}
	for _, u := range candidates {
		h := extractURLHost(u)
		if h == "" {
			continue
		}
		add(h)
		if s := stripWWW(h); s != h {
			add(s)
		}
	}
	for _, p := range ch.Descriptor.AllowedHosts {
		norm := strings.TrimPrefix(strings.ToLower(strings.TrimSpace(p)), "*.")
		add(norm)
	}
	return out
}

// FindChannelForURL matches an https:// URL against another enabled channel, ranking exact/longest
// homeURL host match FIRST and excluding shared auth/commerce/CDN parents so tv.apple.com routes
// to Apple TV+ (never Apple Music via apple.com) and v.qq.com routes to Tencent Video.
func (c *ChannelCatalog) FindChannelForURL(rawURL, excludePluginID string, isEnabled func(string) bool) *models.ChannelInfo {
	host := extractURLHost(rawURL)
	if host == "" || isSharedAuthHost(host) || isExcludedSharedHost(host) {
		return nil
	}
	var best *models.ChannelInfo
	bestScore := 0
	for i := range c.Channels {
		ch := &c.Channels[i]
		if excludePluginID != "" && strings.EqualFold(ch.PluginID(), excludePluginID) {
			continue
		}
		if isEnabled != nil && !isEnabled(ch.PluginID()) {
			continue
		}
		score := channelMatchScore(ch, host)
		if score > bestScore {
			bestScore = score
			best = ch
		}
	}
	return best
}

func channelMatchScore(ch *models.ChannelInfo, host string) int {
	stripWWW := func(h string) string {
		if len(h) > 4 && strings.HasPrefix(h, "www.") {
			return h[4:]
		}
		return h
	}
	best := 0
	consider := func(pattern string, base int) {
		p := strings.ToLower(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(pattern), "*."), "."))
		if p == "" || isSharedAuthHost(p) || isExcludedSharedHost(p) {
			return
		}
		if hostMatchesPattern(host, p) {
			score := base + len(p)
			if host == p || stripWWW(host) == stripWWW(p) {
				score += 1000
			}
			if score > best {
				best = score
			}
		}
	}
	if h := extractURLHost(ch.Descriptor.HomeURL); h != "" {
		consider(h, 500)
		consider(stripWWW(h), 450)
	}
	for _, r := range ch.Descriptor.RegionPresets {
		if h := extractURLHost(r.HomeURL); h != "" {
			consider(h, 400)
			consider(stripWWW(h), 350)
		}
		for _, p := range r.AllowedHosts {
			consider(p, 100)
		}
	}
	for _, p := range ch.Descriptor.AllowedHosts {
		consider(p, 100)
	}
	return best
}

func extractURLHost(rawURL string) string {
	s := strings.TrimSpace(rawURL)
	idx := strings.Index(s, "://")
	if idx < 0 {
		return ""
	}
	rest := s[idx+3:]
	if end := strings.IndexAny(rest, "/?#\\"); end >= 0 {
		rest = rest[:end]
	}
	if at := strings.LastIndex(rest, "@"); at >= 0 {
		rest = rest[at+1:]
	}
	if rest == "" {
		return ""
	}
	if strings.HasPrefix(rest, "[") {
		if closeIdx := strings.Index(rest, "]"); closeIdx >= 0 {
			return strings.ToLower(rest[1:closeIdx])
		}
		return ""
	}
	if colon := strings.Index(rest, ":"); colon >= 0 {
		rest = rest[:colon]
	}
	return strings.ToLower(strings.TrimSuffix(rest, "."))
}

func hostMatchesPattern(host, pattern string) bool {
	h := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	p := strings.ToLower(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(pattern), "*."), "."))
	if h == "" || p == "" {
		return false
	}
	return h == p || strings.HasSuffix(h, "."+p)
}

var excludedSharedHosts = map[string]bool{
	"cloudfront.net":        true,
	"akamaized.net":         true,
	"myqcloud.com":          true,
	"amazon.com":            true,
	"amazon.co.uk":          true,
	"amazon.co.jp":          true,
	"amazon.de":             true,
	"amazon.ca":             true,
	"amazon.com.au":         true,
	"media-amazon.com":      true,
	"ssl-images-amazon.com": true,
	"google.com":            true,
	"apple.com":             true,
	"qq.com":                true,
	"163.com":               true,
	"microsoft.com":         true,
	"akamaihd.net":          true,
	"fastly.net":            true,
	"googlevideo.com":       true,
	"ytimg.com":             true,
	"ggpht.com":             true,
	"googleusercontent.com": true,
	"ttvnw.net":             true,
	"jtvnw.net":             true,
	"twitchcdn.net":         true,
	"scdn.co":               true,
	"spotifycdn.com":        true,
	"mzstatic.com":          true,
	"youtube-nocookie.com":  true,
}

func isExcludedSharedHost(host string) bool {
	h := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(host), "."))
	if excludedSharedHosts[h] {
		return true
	}
	for _, apex := range []string{"cloudfront.net", "akamaized.net", "myqcloud.com", "akamaihd.net", "fastly.net"} {
		if strings.HasSuffix(h, "."+apex) {
			return true
		}
	}
	return false
}

func hasAuthSubdomainPrefix(host string) bool {
	for _, p := range []string{"signin.", "ap.", "account.", "accounts.", "auth.", "login.", "passport.", "id.", "oauth.", "ptlogin2.", "xui.", "sso.", "secure."} {
		if strings.HasPrefix(host, p) {
			return true
		}
	}
	return strings.Contains(host, ".account.")
}

var sharedAuthHostSet = map[string]bool{
	"accounts.google.com":       true,
	"accounts.youtube.com":      true,
	"apis.google.com":           true,
	"oauth2.googleapis.com":     true,
	"gds.google.com":            true,
	"consent.google.com":        true,
	"myaccount.google.com":      true,
	"ssl.gstatic.com":           true,
	"gstatic.com":               true,
	"appleid.apple.com":         true,
	"idmsa.apple.com":           true,
	"login.microsoftonline.com": true,
	"login.live.com":            true,
	"graph.qq.com":              true,
	"open.weixin.qq.com":        true,
	"ptlogin2.qq.com":           true,
	"xui.ptlogin2.qq.com":       true,
}

func isSharedAuthHost(host string) bool {
	return sharedAuthHostSet[strings.ToLower(strings.TrimSpace(host))]
}

func resolveCategory(desc coreabi.WebChannelDescriptor) string {
	if strings.TrimSpace(desc.Category) != "" {
		return strings.ToLower(strings.TrimSpace(desc.Category))
	}
	id := strings.ToLower(desc.ID)
	home := strings.ToLower(desc.HomeURL)
	for _, k := range []string{"spotify", "music", "podcasts", "audible", "netease", "qqmusic", "ximalaya", "soundcloud"} {
		if strings.Contains(id, k) || strings.Contains(home, k) {
			return "music"
		}
	}
	for _, k := range []string{"weread", "kindle", "read.amazon."} {
		if strings.Contains(id, k) || strings.Contains(home, k) {
			return "reading"
		}
	}
	for _, k := range []string{"bilibili", "douyin", "iqiyi", "mgtv", "migu", "mini4k", "tencent", "xigua", "youku"} {
		if strings.Contains(id, k) || strings.Contains(home, k) {
			return "cn"
		}
	}
	return "international"
}

func resolveSection(category string) models.ChannelSection {
	switch category {
	case "music":
		return models.SectionListening
	case "reading":
		return models.SectionReading
	default:
		return models.SectionWatching
	}
}

func resolveIconName(section models.ChannelSection, slug string) string {
	switch section {
	case models.SectionReading:
		return "accessories-dictionary-symbolic"
	case models.SectionListening:
		if strings.Contains(slug, "podcast") || strings.Contains(slug, "ximalaya") {
			return "audio-input-microphone-symbolic"
		}
		return "audio-x-generic-symbolic"
	default:
		if strings.Contains(slug, "netflix") || strings.Contains(slug, "imdb") {
			return "applications-multimedia-symbolic"
		}
		return "video-display-symbolic"
	}
}

func buildNetflixDescriptor() coreabi.WebChannelDescriptor {
	return coreabi.WebChannelDescriptor{
		ID:              NetflixPluginID,
		Name:            "Netflix",
		SystemImage:     "film.stack",
		HomeURL:         "https://www.netflix.com/browse",
		AllowedHosts:    []string{"netflix.com", "nflxvideo.net", "nflxext.com", "nflximg.net", "nflxso.net"},
		AuthHosts:       []string{"netflix.com", "help.netflix.com", "account.netflix.com"},
		HistoryPatterns: []string{"/watch/"},
		Category:        "international",
		RecentlyEnjoyed: &coreabi.WebChannelRecentlyEnjoyedConfig{
			MediaKind:       "movie_or_tv",
			CoverAspect:     "poster",
			DrmProtected:    true,
			CoverStrategies: []string{"jsonLD", "ogImage", "catalogEnrich"},
			DomSelectors: &coreabi.WebChannelDOMSelectors{
				Title:    []string{`[data-uia="video-title"] h4`, `[data-uia="video-title"]`},
				Subtitle: []string{`[data-uia="video-title"] span`},
			},
			Enrichment: "imdb",
		},
	}
}

func buildPrimeVideoDescriptor() coreabi.WebChannelDescriptor {
	return coreabi.WebChannelDescriptor{
		ID:              PrimeVideoPluginID,
		Name:            "Prime Video",
		SystemImage:     "tv",
		HomeURL:         "https://www.primevideo.com/",
		AllowedHosts:    []string{"primevideo.com", "amazonvideo.com", "media-amazon.com", "ssl-images-amazon.com", "aiv-cdn.net", "aiv-delivery.net"},
		AuthHosts:       []string{"amazon.com", "amazon.co.jp", "amazon.co.uk", "amazon.de", "signin.aws.amazon.com", "ap.amazon.com"},
		DefaultRegionID: "global",
		RegionPresets: []coreabi.WebChannelRegionPreset{
			{ID: "global", Label: "Global (primevideo.com)", HomeURL: "https://www.primevideo.com/", AllowedHosts: []string{"primevideo.com"}},
			{ID: "us", Label: "United States (amazon.com)", HomeURL: "https://www.amazon.com/gp/video", AllowedHosts: []string{"amazon.com"}},
			{ID: "jp", Label: "Japan (amazon.co.jp)", HomeURL: "https://www.amazon.co.jp/gp/video", AllowedHosts: []string{"amazon.co.jp"}},
			{ID: "uk", Label: "United Kingdom (amazon.co.uk)", HomeURL: "https://www.amazon.co.uk/gp/video", AllowedHosts: []string{"amazon.co.uk"}},
			{ID: "de", Label: "Germany (amazon.de)", HomeURL: "https://www.amazon.de/gp/video", AllowedHosts: []string{"amazon.de"}},
		},
		HistoryPatterns: []string{"/detail/", "/gp/video/detail/"},
		Category:        "international",
		RecentlyEnjoyed: &coreabi.WebChannelRecentlyEnjoyedConfig{
			MediaKind:       "movie_or_tv",
			CoverAspect:     "poster",
			DrmProtected:    true,
			CoverStrategies: []string{"jsonLD", "ogImage", "catalogEnrich"},
			DomSelectors: &coreabi.WebChannelDOMSelectors{
				Title: []string{".atvwebplayersdk-title-text"},
			},
			Enrichment: "imdb",
		},
	}
}
