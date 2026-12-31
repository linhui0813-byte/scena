package state

import (
	"os"
	"strings"
	"sync"

	"github.com/xiaolai/scena/apps/linux"
)

var (
	i18nMu       sync.RWMutex
	i18nLoad     bool
	i18nMap      map[string]string
	i18nOverride string
)

// NormalizeUILanguage maps persisted or CLI language identifiers to "en", "zh-Hans", or "" (system default).
func NormalizeUILanguage(lang string) string {
	norm := strings.ToLower(strings.ReplaceAll(strings.TrimSpace(lang), "_", "-"))
	switch {
	case norm == "en", strings.HasPrefix(norm, "en-"):
		return "en"
	case norm == "zh", norm == "zh-hans", norm == "zh-cn",
		strings.HasPrefix(norm, "zh-hans-"), strings.HasPrefix(norm, "zh-cn-"):
		return "zh-Hans"
	default:
		return ""
	}
}

// SetLanguageOverride overrides the active interface language and clears the catalog cache.
func SetLanguageOverride(lang string) {
	norm := NormalizeUILanguage(lang)
	i18nMu.Lock()
	i18nOverride = norm
	i18nLoad = false
	i18nMap = nil
	i18nMu.Unlock()
}

// LanguageOverride returns the active interface language override ("en", "zh-Hans", or "" for system).
func LanguageOverride() string {
	i18nMu.RLock()
	defer i18nMu.RUnlock()
	return i18nOverride
}

// Tr returns the localized string from embedded Spina-generated gettext catalogs honoring
// an explicit override or LANGUAGE -> LC_ALL -> LC_MESSAGES -> LANG, otherwise returns fallback verbatim.
func Tr(key, fallback string) string {
	i18nMu.RLock()
	loaded := i18nLoad
	m := i18nMap
	i18nMu.RUnlock()
	if !loaded {
		i18nMu.Lock()
		if !i18nLoad {
			locale := i18nOverride
			if locale == "" {
				locale = ResolveLocalePreference()
			}
			i18nMap = loadEmbeddedCatalog(locale)
			i18nLoad = true
		}
		m = i18nMap
		i18nMu.Unlock()
	}
	if m != nil {
		if v, ok := m[key]; ok && v != "" {
			return v
		}
	}
	return fallback
}

// ResetI18nCache reloads locale selection from environment on the next Tr() call (used in tests).
func ResetI18nCache() {
	i18nMu.Lock()
	i18nLoad = false
	i18nMap = nil
	i18nMu.Unlock()
}

// ResolveLocalePreference returns the first preferred locale code from LANGUAGE, LC_ALL, LC_MESSAGES, or LANG.
func ResolveLocalePreference() string {
	if language := strings.TrimSpace(os.Getenv("LANGUAGE")); language != "" {
		// GNU gettext LANGUAGE supports colon-separated fallback list (e.g. "zh_CN:en").
		for _, part := range strings.Split(language, ":") {
			part = strings.TrimSpace(part)
			if part != "" {
				return part
			}
		}
	}
	for _, env := range []string{"LC_ALL", "LC_MESSAGES", "LANG"} {
		if val := strings.TrimSpace(os.Getenv(env)); val != "" {
			return val
		}
	}
	return ""
}

func loadEmbeddedCatalog(locale string) map[string]string {
	low := strings.ToLower(locale)
	switch {
	case strings.HasPrefix(low, "zh"):
		return ParsePOCatalog(string(linux.ZhHansPO))
	case strings.HasPrefix(low, "en"):
		return ParsePOCatalog(string(linux.EnPO))
	default:
		return nil
	}
}

// ParsePOCatalog extracts msgctxt -> msgstr entries from Spina-generated gettext .po files.
func ParsePOCatalog(content string) map[string]string {
	out := map[string]string{}
	var ctx, str string
	inStr := false
	flush := func() {
		if ctx != "" && str != "" {
			out[ctx] = str
		}
		ctx = ""
		str = ""
		inStr = false
	}
	for _, line := range strings.Split(content, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			flush()
			continue
		}
		if strings.HasPrefix(line, "msgctxt ") {
			ctx = unquotePO(strings.TrimPrefix(line, "msgctxt "))
			inStr = false
		} else if strings.HasPrefix(line, "msgstr ") {
			str = unquotePO(strings.TrimPrefix(line, "msgstr "))
			inStr = true
		} else if inStr && strings.HasPrefix(line, "\"") {
			str += unquotePO(line)
		}
	}
	flush()
	return out
}

func unquotePO(s string) string {
	s = strings.TrimSpace(s)
	if len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
		s = s[1 : len(s)-1]
	}
	s = strings.ReplaceAll(s, `\"`, `"`)
	s = strings.ReplaceAll(s, `\n`, "\n")
	return s
}
