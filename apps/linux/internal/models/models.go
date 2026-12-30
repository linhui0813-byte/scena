package models

import (
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
)

// ChannelSection mirrors macOS/Windows navigation groupings.
type ChannelSection string

const (
	SectionWatching  ChannelSection = "watching"
	SectionListening ChannelSection = "listening"
	SectionReading   ChannelSection = "reading"
)

// ChannelInfo describes a built-in or plugin streaming channel validated by Rust core.
type ChannelInfo struct {
	Slug          string
	Summary       string
	DataStoreUUID string
	ManifestPath  string
	IsBuiltIn     bool
	Section       ChannelSection
	Category      string
	MediaKind     string
	CoverAspect   string
	DrmProtected  bool
	IconName      string
	Descriptor    coreabi.WebChannelDescriptor
}

func (c ChannelInfo) PluginID() string { return c.Descriptor.ID }
func (c ChannelInfo) Name() string     { return c.Descriptor.Name }

// Preferences persists user settings atomically under XDG_CONFIG_HOME/scena/preferences.json.
type Preferences struct {
	Theme                           string              `json:"theme"`
	Volume                          float64             `json:"volume"`
	PlaybackSpeed                   float64             `json:"playbackSpeed"`
	AutoNextEpisode                 bool                `json:"autoNextEpisode"`
	LoopEnabled                     bool                `json:"loopEnabled"`
	DoubanEnabled                   bool                `json:"doubanEnabled"`
	LibraryFolders                  []string            `json:"libraryFolders"`
	DisabledChannelIDs              []string            `json:"disabledChannelIDs"`
	IsolatedChannelIDs              []string            `json:"isolatedChannelIDs,omitempty"`
	SecretChannelIDs                []string            `json:"secretChannelIDs,omitempty"`
	ClearSecretOnExit               bool                `json:"clearSecretOnExit,omitempty"`
	ProfileMigrationNoticeDismissed bool                `json:"profileMigrationNoticeDismissed,omitempty"`
	SelectedRegionByID              map[string]string   `json:"selectedRegionByID"`
	ExtraAllowedHosts               map[string][]string `json:"extraAllowedHosts"`
	WidevineCDMPath                 string              `json:"widevineCDMPath"`
	ImdbDatabasePath                string              `json:"imdbDatabasePath"`
	LastRoute                       string              `json:"lastRoute"`
	SubtitlePath                    string              `json:"subtitlePath,omitempty"`
	VideoWallTiles                  []TubeWallTile      `json:"videoWallTiles,omitempty"`
}

// LocalMediaItem represents a scanned local video/audio file enriched with Rust core metadata.
type LocalMediaItem struct {
	Path        string
	Title       string
	Kind        string
	Year        *int
	Season      *int
	Episode     *int
	SourceTags  []string
	Plot        string
	// Sidecar/playback flags
	PosterPath    string
	IMDbID        string
	IMDbRating    *float64
	SubtitlePaths []string
}

// PodcastStoreDocument persists podcast subscriptions atomically with mutex guard.
type PodcastStoreDocument struct {
	SchemaVersion int                   `json:"schemaVersion"`
	Shows         []coreabi.PodcastShow `json:"shows"`
}

// TubeWallTile describes a single stream tile on the Video Wall.
// Runtime playback/audio flags are excluded from persistence.
type TubeWallTile struct {
	ID         string  `json:"id"`
	Title      string  `json:"title"`
	Source     string  `json:"source"`
	Subtitle   string  `json:"subtitle"`
	IsAudioOn  bool    `json:"-"`
	IsPlaying  bool    `json:"-"`
	Progress   float64 `json:"progress,omitempty"`
	Duration   float64 `json:"duration,omitempty"`
	Resolution string  `json:"resolution,omitempty"`
}

// WidevineStatus summarizes runtime-only Widevine CDM discovery (never bundled).
type WidevineStatus struct {
	Found     bool   `json:"found"`
	Path      string `json:"path,omitempty"`
	Source    string `json:"source,omitempty"`
	Version   string `json:"version,omitempty"`
	Security  string `json:"security,omitempty"`
	ErrorText string `json:"error,omitempty"`
}

// Route represents a parsed scena://route/* destination.
type Route struct {
	Kind      string // recently-enjoyed, cinema, local-media, podcasts, videowall, settings, channel
	ChannelID string
	RawURL    string
}
