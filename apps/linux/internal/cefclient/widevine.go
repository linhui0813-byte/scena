package cefclient

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	"github.com/xiaolai/scena/apps/linux/internal/models"
)

// CandidateDir pairs a directory path with its human-readable discovery source.
type CandidateDir struct {
	Dir    string
	Source string
}

// DiscoverWidevineCDM inspects runtime user-installed CDM locations only.
// ZERO Widevine binaries are ever downloaded, staged, or bundled by Scena.
func DiscoverWidevineCDM(configuredPath string, scenaDataDir string) models.WidevineStatus {
	return DiscoverWidevineCDMInDirs(candidatePaths(configuredPath, scenaDataDir))
}

// DiscoverWidevineCDMInDirs checks an explicit list of directories (test-injectable).
func DiscoverWidevineCDMInDirs(candidates []CandidateDir) models.WidevineStatus {
	for _, c := range candidates {
		if st, ok := validateCDMDir(c.Dir, c.Source); ok {
			return st
		}
	}
	return models.WidevineStatus{
		Found:     false,
		Security:  "Software L3 (not configured)",
		ErrorText: "Widevine CDM not found in user profile or installed browsers.",
	}
}

func candidatePaths(configuredPath, scenaDataDir string) []CandidateDir {
	out := make([]CandidateDir, 0, 16)
	add := func(p, src string) {
		p = strings.TrimSpace(p)
		if p == "" {
			return
		}
		if strings.HasSuffix(p, ".so") {
			p = filepath.Dir(p)
		}
		out = append(out, CandidateDir{Dir: p, Source: src})
	}

	// 1. User-configured path from Preferences.
	add(configuredPath, "User configured")

	// 2. User-managed Scena runtime directory.
	if scenaDataDir != "" {
		add(filepath.Join(scenaDataDir, "widevine"), "Scena user directory")
	}

	home, _ := os.UserHomeDir()
	if home == "" {
		return out
	}

	// 3. System-wide Chrome/Chromium/Brave/Vivaldi Widevine installs.
	systemDirs := []CandidateDir{
		{Dir: "/opt/google/chrome/WidevineCdm", Source: "Google Chrome"},
		{Dir: "/opt/brave.com/brave/WidevineCdm", Source: "Brave"},
		{Dir: "/opt/vivaldi/WidevineCdm", Source: "Vivaldi"},
		{Dir: "/usr/lib/chromium/WidevineCdm", Source: "Chromium"},
		{Dir: "/usr/lib/chromium-browser/WidevineCdm", Source: "Chromium"},
	}
	out = append(out, systemDirs...)

	// 4. User browser component updater directories.
	browserConfigs := []CandidateDir{
		{Dir: filepath.Join(home, ".config/google-chrome/WidevineCdm"), Source: "Google Chrome profile"},
		{Dir: filepath.Join(home, ".config/chromium/WidevineCdm"), Source: "Chromium profile"},
		{Dir: filepath.Join(home, ".config/BraveSoftware/Brave-Browser/WidevineCdm"), Source: "Brave profile"},
		{Dir: filepath.Join(home, ".config/vivaldi/WidevineCdm"), Source: "Vivaldi profile"},
	}
	for _, bc := range browserConfigs {
		out = append(out, bc)
		if entries, err := os.ReadDir(bc.Dir); err == nil {
			for _, e := range entries {
				if e.IsDir() {
					out = append(out, CandidateDir{Dir: filepath.Join(bc.Dir, e.Name()), Source: bc.Source})
				}
			}
		}
	}

	// 5. Firefox GMP Widevine profile directories.
	gmpRoot := filepath.Join(home, ".mozilla/firefox")
	if profs, err := os.ReadDir(gmpRoot); err == nil {
		for _, p := range profs {
			if !p.IsDir() {
				continue
			}
			wvDir := filepath.Join(gmpRoot, p.Name(), "gmp-widevinecdm")
			if vers, err := os.ReadDir(wvDir); err == nil {
				for _, v := range vers {
					if v.IsDir() {
						out = append(out, CandidateDir{Dir: filepath.Join(wvDir, v.Name()), Source: "Firefox GMP"})
					}
				}
			}
		}
	}
	return out
}

func platformSpecificSubdir() string {
	switch runtime.GOARCH {
	case "arm64":
		return filepath.Join("_platform_specific", "linux_arm64")
	default:
		return filepath.Join("_platform_specific", "linux_x64")
	}
}

func validateCDMDir(dir, source string) (models.WidevineStatus, bool) {
	soCandidates := []string{
		filepath.Join(dir, "libwidevinecdm.so"),
		filepath.Join(dir, platformSpecificSubdir(), "libwidevinecdm.so"),
	}
	var foundSO string
	for _, p := range soCandidates {
		if st, err := os.Stat(p); err == nil && !st.IsDir() && st.Size() > 0 {
			foundSO = p
			break
		}
	}
	if foundSO == "" {
		return models.WidevineStatus{}, false
	}

	version := ""
	manifestPath := filepath.Join(dir, "manifest.json")
	if raw, err := os.ReadFile(manifestPath); err == nil {
		var m struct {
			Version string `json:"version"`
		}
		if json.Unmarshal(raw, &m) == nil {
			version = m.Version
		}
	}

	return models.WidevineStatus{
		Found:    true,
		Path:     dir,
		Source:   source,
		Version:  version,
		Security: "Software L3",
	}, true
}
