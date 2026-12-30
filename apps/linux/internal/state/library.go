package state

import (
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
)

var seasonDirPattern = regexp.MustCompile(`(?i)^(?:season\s*\d+|s\d{1,2}|specials)$`)

// ShowRootDir returns the directory containing the show itself, stripping a trailing Season/Specials folder.
func ShowRootDir(mediaPath string) string {
	dir := filepath.Clean(filepath.Dir(mediaPath))
	if seasonDirPattern.MatchString(filepath.Base(dir)) {
		parent := filepath.Dir(dir)
		if parent != "" && parent != dir {
			return filepath.Clean(parent)
		}
	}
	return dir
}

// Unified local media extensions matching core/src/media.rs + supported libmpv containers.
var mediaExtensions = map[string]bool{
	".mp4": true, ".mkv": true, ".webm": true, ".mov": true, ".avi": true, ".m4v": true,
	".ts": true, ".m2ts": true, ".mts": true, ".mpg": true, ".mpeg": true, ".wmv": true,
	".flv": true, ".ogv": true,
	".mp3": true, ".m4a": true, ".flac": true, ".wav": true, ".aiff": true, ".m4b": true,
	".caf": true, ".alac": true, ".aac": true, ".ogg": true, ".opus": true, ".wma": true,
}

var subtitleExtensions = map[string]bool{
	".srt": true, ".vtt": true, ".ass": true, ".ssa": true,
}

// SupportedMediaExtensions returns a sorted list of all recognized media file extensions.
func SupportedMediaExtensions() []string {
	out := make([]string, 0, len(mediaExtensions))
	for ext := range mediaExtensions {
		out = append(out, ext)
	}
	sort.Strings(out)
	return out
}

func canonicalEvalPath(p string) string {
	clean := filepath.Clean(strings.TrimSpace(p))
	if clean == "" {
		return ""
	}
	if resolved, err := filepath.EvalSymlinks(clean); err == nil {
		return filepath.Clean(resolved)
	}
	return clean
}

func isHiddenPathWithKernel(kernel *coreabi.Kernel, path string, hiddenFolders []string) bool {
	if len(hiddenFolders) == 0 {
		return false
	}
	if kernel != nil {
		if res, err := kernel.IsPathHidden(path, hiddenFolders); err == nil {
			return res.Hidden
		}
	}
	return isHiddenPath(path, hiddenFolders)
}

// IsPathHidden reports whether path lies inside any configured hidden folder.
func IsPathHidden(path string, hiddenFolders []string) bool {
	return isHiddenPath(path, hiddenFolders)
}

func isHiddenPath(path string, hiddenFolders []string) bool {
	if len(hiddenFolders) == 0 {
		return false
	}
	candidates := []string{filepath.Clean(path)}
	if eval := canonicalEvalPath(path); eval != "" && eval != candidates[0] {
		candidates = append(candidates, eval)
	}
	for _, h := range hiddenFolders {
		h = strings.TrimSpace(h)
		if h == "" {
			continue
		}
		cleanH := filepath.Clean(h)
		evalH := canonicalEvalPath(h)
		for _, cand := range candidates {
			if cand == cleanH || strings.HasPrefix(cand, cleanH+string(filepath.Separator)) {
				return true
			}
			if evalH != "" && (cand == evalH || strings.HasPrefix(cand, evalH+string(filepath.Separator))) {
				return true
			}
		}
	}
	return false
}

// ScanLibraryFolders inspects configured folders skipping dot-dirs, hidden files, and HiddenFolderPaths,
// enriching entries via Rust media.parse_filename & media.parse_nfo.
func ScanLibraryFolders(kernel *coreabi.Kernel, folders []string, hiddenFolders []string, imdbDBPath string) []models.LocalMediaItem {
	return ScanLibraryFoldersWithCache(kernel, folders, hiddenFolders, imdbDBPath, "")
}

// ScanLibraryFoldersWithCache also applies manual Fix Match IMDb pins from Rust ratings_cache.
func ScanLibraryFoldersWithCache(kernel *coreabi.Kernel, folders []string, hiddenFolders []string, imdbDBPath, ratingsCacheHandle string) []models.LocalMediaItem {
	items := make([]models.LocalMediaItem, 0)
	seen := map[string]bool{}
	for _, root := range folders {
		if root == "" {
			continue
		}
		cleanRoot := filepath.Clean(root)
		if isHiddenPathWithKernel(kernel, cleanRoot, hiddenFolders) {
			continue
		}
		_ = filepath.WalkDir(cleanRoot, func(p string, d os.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			name := d.Name()
			if d.IsDir() {
				// Never descend into dot-directories (except the explicit root itself) or hidden folders.
				if p != cleanRoot && strings.HasPrefix(name, ".") {
					return filepath.SkipDir
				}
				if isHiddenPathWithKernel(kernel, p, hiddenFolders) {
					return filepath.SkipDir
				}
				return nil
			}
			if strings.HasPrefix(name, ".") || isHiddenPathWithKernel(kernel, p, hiddenFolders) {
				return nil
			}
			ext := strings.ToLower(filepath.Ext(p))
			if !mediaExtensions[ext] || seen[p] {
				return nil
			}
			seen[p] = true
			items = append(items, buildLocalMediaItem(kernel, p, imdbDBPath, ratingsCacheHandle))
			return nil
		})
	}
	sort.Slice(items, func(i, j int) bool {
		return strings.ToLower(items[i].Title) < strings.ToLower(items[j].Title)
	})
	return items
}

func buildLocalMediaItem(kernel *coreabi.Kernel, path, imdbDBPath, ratingsCacheHandle string) models.LocalMediaItem {
	dir := filepath.Dir(path)
	stem := strings.TrimSuffix(filepath.Base(path), filepath.Ext(path))
	item := models.LocalMediaItem{
		Path:  path,
		Title: stem,
		Kind:  "movie",
	}

	filenameTitle := stem
	if kernel != nil {
		if parsed, err := kernel.ParseMediaFilename(path); err == nil {
			item.Title = parsed.Title
			filenameTitle = parsed.Title
			item.Kind = parsed.Kind
			item.Year = parsed.Year
			item.Season = parsed.Season
			item.Episode = parsed.Episode
			item.SourceTags = parsed.SourceTags
		}
	}

	// Preserve filename-parsed series title before episode-specific .nfo files overwrite item.Title,
	// then consistently read tvshow.nfo (from dir or parent show root) so episodes with and without
	// individual .nfo files always share the exact same ShowTitle.
	isTV := item.Kind == "tv" || item.Kind == "episode" || item.Season != nil
	if isTV {
		item.ShowTitle = strings.TrimSpace(filenameTitle)
		showRoot := ShowRootDir(path)
		tvCandidates := []string{filepath.Join(dir, "tvshow.nfo")}
		if showRoot != filepath.Clean(dir) {
			tvCandidates = append(tvCandidates, filepath.Join(showRoot, "tvshow.nfo"))
		}
		for _, tvCand := range tvCandidates {
			if raw, err := os.ReadFile(tvCand); err == nil && kernel != nil {
				if nfo, err := kernel.ParseNFOBytes(raw); err == nil && nfo.Title != nil && strings.TrimSpace(*nfo.Title) != "" {
					item.ShowTitle = strings.TrimSpace(*nfo.Title)
					break
				}
			}
		}
	}

	// Sidecar .nfo metadata (raw bytes passed as dataBase64 to preserve UTF-16/legacy encodings).
	nfoCandidates := []string{
		filepath.Join(dir, stem+".nfo"),
		filepath.Join(dir, "movie.nfo"),
		filepath.Join(dir, "tvshow.nfo"),
	}
	for _, cand := range nfoCandidates {
		if raw, err := os.ReadFile(cand); err == nil && kernel != nil {
			if nfo, err := kernel.ParseNFOBytes(raw); err == nil {
				if nfo.Title != nil && *nfo.Title != "" {
					item.Title = *nfo.Title
				}
				if nfo.Year != nil {
					item.Year = nfo.Year
				}
				if nfo.Plot != nil {
					item.Plot = *nfo.Plot
				}
				if nfo.IMDBID != nil && *nfo.IMDBID != "" {
					item.IMDbID = *nfo.IMDBID
				}
				if nfo.DoubanID != nil && *nfo.DoubanID != "" {
					item.DoubanID = *nfo.DoubanID
				}
				if len(nfo.Genres) > 0 {
					item.Genres = append([]string(nil), nfo.Genres...)
				}
				if len(nfo.Cast) > 0 {
					for i, member := range nfo.Cast {
						if i >= 10 {
							break
						}
						if name := strings.TrimSpace(member.Name); name != "" {
							item.Cast = append(item.Cast, name)
						}
					}
				}
				if nfo.Runtime != nil && *nfo.Runtime > 0 {
					rt := *nfo.Runtime
					item.RuntimeMinutes = &rt
				}
				for _, r := range nfo.Ratings {
					src := strings.ToLower(r.Source)
					if src == "douban" && r.Value > 0 && item.DoubanScore == nil {
						v := r.Value
						item.DoubanScore = &v
					} else if src == "imdb" && r.Value > 0 && item.IMDbRating == nil {
						v := r.Value
						item.IMDbRating = &v
					}
				}
				if item.IMDbRating == nil && nfo.LegacyRating != nil && *nfo.LegacyRating > 0 {
					v := *nfo.LegacyRating
					item.IMDbRating = &v
				}
			}
			break
		}
	}

	// Apply manual Fix Match pin override from Rust ratings_cache (takes precedence over NFO).
	if kernel != nil && ratingsCacheHandle != "" {
		if pin, err := kernel.GetRatingsPin(ratingsCacheHandle, "local:"+path); err == nil && pin != nil {
			if pin.IMDbID != nil && strings.TrimSpace(*pin.IMDbID) != "" {
				item.IMDbID = strings.TrimSpace(*pin.IMDbID)
			}
			if pin.DoubanID != nil && strings.TrimSpace(*pin.DoubanID) != "" {
				item.DoubanID = strings.TrimSpace(*pin.DoubanID)
			}
			if pin.DoubanScore != nil && *pin.DoubanScore > 0 {
				sc := *pin.DoubanScore
				item.DoubanScore = &sc
			}
		}
	}
	if kernel != nil && item.IMDbID != "" && imdbDBPath != "" {
		if rating, err := kernel.LookupIMDbRating(imdbDBPath, item.IMDbID); err == nil && rating.Found && rating.Record != nil {
			r := rating.Record.Rating
			item.IMDbRating = &r
		}
	}

	// Sidecar poster discovery.
	for _, name := range []string{stem + "-poster.jpg", stem + "-poster.png", stem + ".jpg", stem + ".png", "poster.jpg", "poster.png", "cover.jpg", "folder.jpg"} {
		cand := filepath.Join(dir, name)
		if st, err := os.Stat(cand); err == nil && !st.IsDir() {
			item.PosterPath = cand
			break
		}
	}

	// Sibling subtitle discovery (exact stem or explicit delimiter so Episode1.mp4 never grabs Episode10.srt).
	if entries, err := os.ReadDir(dir); err == nil {
		for _, e := range entries {
			if e.IsDir() || strings.HasPrefix(e.Name(), ".") {
				continue
			}
			if MatchesSubtitleStem(stem, e.Name()) {
				item.SubtitlePaths = append(item.SubtitlePaths, filepath.Join(dir, e.Name()))
			}
		}
	}
	return item
}

// MatchesSubtitleStem returns true only when subFilename matches videoStem exactly or followed by '.', '_', '-', or ' '.
func MatchesSubtitleStem(videoStem, subFilename string) bool {
	ext := strings.ToLower(filepath.Ext(subFilename))
	if !subtitleExtensions[ext] {
		return false
	}
	subStem := strings.ToLower(strings.TrimSuffix(subFilename, filepath.Ext(subFilename)))
	target := strings.ToLower(videoStem)
	if subStem == target {
		return true
	}
	if !strings.HasPrefix(subStem, target) || len(subStem) <= len(target) {
		return false
	}
	sep := subStem[len(target)]
	return sep == '.' || sep == '_' || sep == '-' || sep == ' '
}
