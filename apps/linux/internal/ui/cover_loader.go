package ui

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const maxCoverBytes = 4 * 1024 * 1024

// coverCache caches downloaded https:// artwork on disk under XDG_CACHE_HOME/scena/covers
// so Recently Enjoyed cards display cover images asynchronously without blocking GTK main thread.
// Multiple cards sharing the same in-flight URL all receive the completion callback.
type coverCache struct {
	mu       sync.Mutex
	dir      string
	inFlight map[string][]func(string)
	failed   map[string]bool
	fetchFn  func(rawURL, destPath string) bool
	fetchRef func(rawURL, referer, destPath string) bool
}

func newCoverCache() *coverCache {
	base := os.Getenv("XDG_CACHE_HOME")
	if base == "" {
		if h, err := os.UserHomeDir(); err == nil {
			base = filepath.Join(h, ".cache")
		} else {
			base = os.TempDir()
		}
	}
	dir := filepath.Join(base, "scena", "covers")
	_ = os.MkdirAll(dir, 0o700)
	return &coverCache{
		dir:      dir,
		inFlight: map[string][]func(string){},
		failed:   map[string]bool{},
		fetchFn:  fetchCoverHTTPS,
		fetchRef: fetchCoverHTTPSWithReferer,
	}
}

// resolveLocal returns a readable local image path immediately if cached or already local.
func (c *coverCache) resolveLocal(artwork string, onReady func(localPath string)) string {
	return c.resolveLocalWithReferer(artwork, "", onReady)
}

// resolveLocalWithReferer downloads https:// artwork with an optional Referer header.
func (c *coverCache) resolveLocalWithReferer(artwork, referer string, onReady func(localPath string)) string {
	art := strings.TrimSpace(artwork)
	if art == "" {
		return ""
	}
	if strings.HasPrefix(art, "file://") {
		art = strings.TrimPrefix(art, "file://")
	}
	if !strings.HasPrefix(strings.ToLower(art), "https://") {
		if strings.HasPrefix(strings.ToLower(art), "http://") || strings.Contains(art, "..") {
			return ""
		}
		if st, err := os.Stat(art); err == nil && !st.IsDir() {
			return art
		}
		return ""
	}

	sum := sha256.Sum256([]byte(art))
	localPath := filepath.Join(c.dir, hex.EncodeToString(sum[:16])+".img")
	if st, err := os.Stat(localPath); err == nil && st.Size() > 0 {
		return localPath
	}

	c.mu.Lock()
	if c.failed[art] {
		c.mu.Unlock()
		return ""
	}
	if waiters, active := c.inFlight[art]; active {
		if onReady != nil {
			c.inFlight[art] = append(waiters, onReady)
		}
		c.mu.Unlock()
		return ""
	}
	var initial []func(string)
	if onReady != nil {
		initial = []func(string){onReady}
	}
	c.inFlight[art] = initial
	fetcher := c.fetchFn
	refFetcher := c.fetchRef
	c.mu.Unlock()

	go func() {
		var ok bool
		if referer != "" && refFetcher != nil {
			ok = refFetcher(art, referer, localPath)
		} else if fetcher != nil {
			ok = fetcher(art, localPath)
		} else {
			ok = fetchCoverHTTPSWithReferer(art, referer, localPath)
		}
		c.mu.Lock()
		waiters := c.inFlight[art]
		delete(c.inFlight, art)
		if !ok {
			c.failed[art] = true
		}
		c.mu.Unlock()
		if ok {
			for _, cb := range waiters {
				cb(localPath)
			}
		}
	}()
	return ""
}

func fetchCoverHTTPS(rawURL, destPath string) bool {
	return fetchCoverHTTPSWithReferer(rawURL, "", destPath)
}

func fetchCoverHTTPSWithReferer(rawURL, referer, destPath string) bool {
	client := &http.Client{
		Timeout: 10 * time.Second,
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 4 || !strings.EqualFold(req.URL.Scheme, "https") {
				return http.ErrUseLastResponse
			}
			return nil
		},
	}
	parsed, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || !strings.EqualFold(parsed.Scheme, "https") || parsed.Host == "" {
		return false
	}
	req, err := http.NewRequest(http.MethodGet, parsed.String(), nil)
	if err != nil {
		return false
	}
	if referer != "" && !strings.ContainsAny(referer, "\r\n") {
		if refParsed, rErr := url.Parse(strings.TrimSpace(referer)); rErr == nil && strings.EqualFold(refParsed.Scheme, "https") && refParsed.Host != "" {
			req.Header.Set("Referer", refParsed.String())
		}
	}
	req.Header.Set("User-Agent", "Scena/1.0 (Linux)")
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return false
	}
	ct := strings.ToLower(resp.Header.Get("Content-Type"))
	if ct != "" && !strings.HasPrefix(ct, "image/") {
		return false
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxCoverBytes+1))
	if err != nil || len(data) == 0 || len(data) > maxCoverBytes {
		return false
	}
	tmp, err := os.CreateTemp(filepath.Dir(destPath), ".cover-*.tmp")
	if err != nil {
		return false
	}
	tmpPath := tmp.Name()
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpPath)
		return false
	}
	_ = tmp.Close()
	if err := os.Rename(tmpPath, destPath); err != nil {
		_ = os.Remove(tmpPath)
		return false
	}
	return true
}
