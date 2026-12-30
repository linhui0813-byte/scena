package ui

import (
	"context"
	"fmt"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

func (h *PreferencesDialogHolder) buildRatingsPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.ratings", "Ratings"))
	page.SetIconName("starred-symbolic")
	h.pagesByName["ratings"] = page

	// 1. IMDb local SQLite database + one-click download + weekly auto-refresh.
	imdbGrp := adw.NewPreferencesGroup()
	imdbGrp.SetTitle(state.Tr("ratings.imdbShort", "IMDb") + " — Offline Ratings Database")
	imdbGrp.SetDescription("Download IMDb's free title.ratings.tsv.gz dataset directly into the local SQLite database.")

	imdbRow := adw.NewActionRow()
	imdbRow.SetTitle(state.Tr("ratings.imdbShort", "IMDb"))
	imdbBtns := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	imdbBtns.SetValign(gtk.AlignCenterValue)

	dlBtn := gtk.NewButtonWithLabel(state.Tr("settings.imdbDownloadNow", "Download & Sync"))
	dlBtn.AddCssClass("suggested-action")
	setA11yLabel(dlBtn, "Download IMDb title.ratings.tsv.gz")
	h.onDownloadIMDb = func(_ gtk.Button) { h.startIMDbDownload() }
	dlBtn.ConnectClicked(&h.onDownloadIMDb)

	impBtn := gtk.NewButtonWithLabel(state.Tr("settings.imdbImportTsvGz", "Import .gz…"))
	setA11yLabel(impBtn, state.Tr("settings.imdbImportGzip", "Import IMDb Gzip"))
	h.onImportIMDb = func(_ gtk.Button) { h.promptImportIMDbGzip() }
	impBtn.ConnectClicked(&h.onImportIMDb)

	imdbBtns.Append(&dlBtn.Widget)
	imdbBtns.Append(&impBtn.Widget)
	imdbRow.AddSuffix(&imdbBtns.Widget)
	h.imdbStatusRow = imdbRow
	imdbGrp.Add(&imdbRow.Widget)

	imdbAutoRow := adw.NewSwitchRow()
	imdbAutoRow.SetTitle(state.Tr("settings.imdbAutoRefresh", "Weekly Auto-Refresh"))
	imdbAutoRow.SetSubtitle("Check weekly on startup and refresh title.ratings.tsv.gz automatically.")
	setA11yLabel(imdbAutoRow, "Weekly IMDb auto-refresh")
	h.imdbAutoRow = imdbAutoRow
	h.imdbAutoNotify.watchBool(&imdbAutoRow.Object, imdbAutoRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.IMDbAutoRefresh = on })
	})
	imdbGrp.Add(&imdbAutoRow.Widget)
	page.Add(imdbGrp)

	// 2. TMDb API key, language & region for posters, overview, IMDb ID mapping & Available On chips.
	tmdbGrp := adw.NewPreferencesGroup()
	tmdbGrp.SetTitle(escMarkup("TMDb Metadata & Streaming Availability"))
	tmdbGrp.SetDescription("Optional free TMDb v3 API key or v4 Bearer token for posters, metadata, and Available On chips.")

	tmdbKeyRow := adw.NewPasswordEntryRow()
	tmdbKeyRow.SetTitle("TMDb API Key / Bearer Token")
	setA11yLabel(tmdbKeyRow, "TMDb API Key or Bearer Token")
	h.tmdbKeyRow = tmdbKeyRow
	h.onTMDBKeyApply = func(_ adw.EntryRow) {
		val := strings.TrimSpace(h.tmdbKeyRow.GetText())
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.TMDBAPIKey = val })
		h.mw.ShowToast("TMDb API key updated")
	}
	tmdbKeyRow.ConnectApply(&h.onTMDBKeyApply)
	h.tmdbKeyNotify.watchString(&tmdbKeyRow.Object, tmdbKeyRow.GetText, func(raw string) {
		if h.suppressEvents {
			return
		}
		val := strings.TrimSpace(raw)
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.TMDBAPIKey = val })
	})
	tmdbGrp.Add(&tmdbKeyRow.Widget)

	tmdbLangs := []string{"en-US", "zh-CN", "ja-JP", "ko-KR", "fr-FR", "de-DE"}
	tmdbLangRow := adw.NewComboRow()
	tmdbLangRow.SetTitle("Metadata Language")
	tmdbLangRow.SetModel(gtk.NewStringList(tmdbLangs))
	setA11yLabel(tmdbLangRow, "TMDb Metadata Language")
	h.tmdbLangRow = tmdbLangRow
	h.tmdbLangNotify.watchUint(&tmdbLangRow.Object, tmdbLangRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(tmdbLangs) {
			return
		}
		lang := tmdbLangs[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.TMDBLanguage = lang })
	})
	tmdbGrp.Add(&tmdbLangRow.Widget)

	tmdbRegions := []string{"US", "CN", "JP", "GB", "DE", "CA", "AU"}
	tmdbRegionRow := adw.NewComboRow()
	tmdbRegionRow.SetTitle("Watch Provider Region")
	tmdbRegionRow.SetModel(gtk.NewStringList(tmdbRegions))
	setA11yLabel(tmdbRegionRow, "TMDb Watch Provider Region")
	h.tmdbRegionRow = tmdbRegionRow
	h.tmdbRegionNotify.watchUint(&tmdbRegionRow.Object, tmdbRegionRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(tmdbRegions) {
			return
		}
		reg := tmdbRegions[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.TMDBRegion = reg })
	})
	tmdbGrp.Add(&tmdbRegionRow.Widget)
	page.Add(tmdbGrp)

	// 3. Opt-in Douban lookup, toolbar visibility & polite 6h circuit breaker.
	doubanGrp := adw.NewPreferencesGroup()
	doubanGrp.SetTitle(escMarkup(state.Tr("ratings.doubanShort", "Douban")) + " (Opt-In)")
	doubanGrp.SetDescription("Disabled by default. Respects rate limits with a persistent 6-hour circuit breaker on HTTP 403/418/429 or CAPTCHA.")

	doubanRow := adw.NewSwitchRow()
	doubanRow.SetTitle(state.Tr("settings.doubanRatingsEnabled", "Enable Douban Ratings Lookup"))
	doubanRow.SetSubtitle("Cached locally via Rust SQLite cache (30-day hit / 24h miss / 6h cooldown).")
	setA11yLabel(doubanRow, state.Tr("settings.doubanRatingsEnabled", "Enable Douban Ratings Lookup"))
	h.doubanRow = doubanRow
	h.doubanNotify.watchBool(&doubanRow.Object, doubanRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.Update(func(p *models.Preferences) { p.DoubanEnabled = on }); err != nil {
			h.mw.ShowToast("Failed to save Douban setting: " + err.Error())
		}
	})
	doubanGrp.Add(&doubanRow.Widget)

	showDoubanRow := adw.NewSwitchRow()
	showDoubanRow.SetTitle("Show Douban Pill in Header Bar")
	showDoubanRow.SetSubtitle("Hidden by default; shows live Douban score next to IMDb when browsing or playing a title.")
	setA11yLabel(showDoubanRow, "Show Douban pill in toolbar")
	h.showDoubanBarRow = showDoubanRow
	h.showDoubanNotify.watchBool(&showDoubanRow.Object, showDoubanRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.ShowDoubanInToolbar = on })
		if h.mw != nil {
			h.mw.RefreshHeaderRatingsVisibility()
		}
	})
	doubanGrp.Add(&showDoubanRow.Widget)

	doubanEP := adw.NewEntryRow()
	doubanEP.SetTitle("Custom Douban Endpoint (optional HTTPS)")
	setA11yLabel(doubanEP, "Custom Douban HTTPS endpoint")
	h.doubanEndpointRow = doubanEP
	h.doubanEPNotify.watchString(&doubanEP.Object, doubanEP.GetText, func(raw string) {
		if h.suppressEvents {
			return
		}
		val := strings.TrimSpace(raw)
		clearedToken := false
		_ = h.app.Prefs.Update(func(p *models.Preferences) {
			nextOrigin := state.EndpointOrigin(val)
			prevOrigin := state.EndpointOrigin(p.DoubanEndpoint)
			p.DoubanEndpoint = val
			// Clear bound credentials whenever endpoint is cleared, invalidated, or changes origin.
			if nextOrigin == "" || nextOrigin != prevOrigin || (p.DoubanTokenOrigin != "" && nextOrigin != state.EndpointOrigin(p.DoubanTokenOrigin)) {
				if p.DoubanToken != "" || p.DoubanTokenOrigin != "" {
					clearedToken = true
				}
				p.DoubanToken = ""
				p.DoubanTokenOrigin = ""
			}
		})
		if clearedToken && h.doubanTokenRow != nil {
			h.suppressEvents = true
			h.doubanTokenRow.SetText("")
			h.suppressEvents = false
		}
	})
	doubanGrp.Add(&doubanEP.Widget)

	doubanTok := adw.NewPasswordEntryRow()
	doubanTok.SetTitle("Douban Bearer Token (optional)")
	setA11yLabel(doubanTok, "Optional Douban Bearer token")
	h.doubanTokenRow = doubanTok
	h.doubanTokNotify.watchString(&doubanTok.Object, doubanTok.GetText, func(raw string) {
		if h.suppressEvents {
			return
		}
		val := strings.TrimSpace(raw)
		_ = h.app.Prefs.Update(func(p *models.Preferences) {
			if val == "" {
				p.DoubanToken = ""
				p.DoubanTokenOrigin = ""
				return
			}
			// Bind token strictly to the current validated custom HTTPS endpoint origin.
			origin := state.EndpointOrigin(p.DoubanEndpoint)
			if origin == "" {
				p.DoubanToken = ""
				p.DoubanTokenOrigin = ""
				return
			}
			p.DoubanToken = val
			p.DoubanTokenOrigin = origin
		})
	})
	doubanGrp.Add(&doubanTok.Widget)

	breakerRow := adw.NewActionRow()
	breakerRow.SetTitle("Circuit Breaker Status")
	resetBrk := gtk.NewButtonWithLabel("Reset Cooldown")
	resetBrk.SetValign(gtk.AlignCenterValue)
	h.onResetBreaker = func(_ gtk.Button) {
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.DoubanBreakerUntilUnix = 0 })
		h.Refresh()
		h.mw.ShowToast("Douban cooldown reset")
	}
	resetBrk.ConnectClicked(&h.onResetBreaker)
	breakerRow.AddSuffix(&resetBrk.Widget)
	h.doubanBreakerRow = breakerRow
	doubanGrp.Add(&breakerRow.Widget)
	page.Add(doubanGrp)

	// 4. Cache maintenance.
	cacheGrp := adw.NewPreferencesGroup()
	cacheGrp.SetTitle(escMarkup(state.Tr("settings.tmdbPurgeCache", "Ratings Cache")))
	cacheRow := adw.NewActionRow()
	cacheRow.SetTitle(escMarkup(state.Tr("settings.tmdbPurgeCache", "Ratings Cache")))
	cacheBtns := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	cacheBtns.SetValign(gtk.AlignCenterValue)
	expBtn := gtk.NewButtonWithLabel(state.Tr("settings.cacheClearExpired", "Clear Expired"))
	setA11yLabel(expBtn, "Clear expired ratings cache entries")
	h.onClearExpired = func(_ gtk.Button) {
		if h.app.Kernel == nil || h.app.RatingsCacheHandle == "" {
			h.mw.ShowToast("Ratings cache unavailable")
			return
		}
		res, err := h.app.Kernel.ClearExpiredRatingsCache(h.app.RatingsCacheHandle)
		if err != nil {
			h.mw.ShowToast("Clear expired failed: " + err.Error())
			return
		}
		h.mw.ShowToast(fmt.Sprintf("Cleared expired (idMap=%d, douban=%d, tmdb=%d)", res.Deleted.IDMap, res.Deleted.DoubanCache, res.Deleted.TMDBCache))
		h.Refresh()
	}
	expBtn.ConnectClicked(&h.onClearExpired)

	clrBtn := gtk.NewButtonWithLabel(state.Tr("settings.tmdbPurgeCache", "Purge Cache"))
	clrBtn.AddCssClass("destructive-action")
	setA11yLabel(clrBtn, state.Tr("settings.tmdbPurgeCache", "Purge ratings cache preserving pins"))
	h.onClearCache = func(_ gtk.Button) {
		if h.app.Kernel == nil || h.app.RatingsCacheHandle == "" {
			return
		}
		if err := h.app.Kernel.ClearRatingsCachePreservingPins(h.app.RatingsCacheHandle); err != nil {
			h.mw.ShowToast("Purge cache failed: " + err.Error())
			return
		}
		h.mw.ShowToast(state.Tr("settings.tmdbCachePurged", "Metadata cache cleared (manual pins preserved)."))
		h.Refresh()
	}
	clrBtn.ConnectClicked(&h.onClearCache)

	cacheBtns.Append(&expBtn.Widget)
	cacheBtns.Append(&clrBtn.Widget)
	cacheRow.AddSuffix(&cacheBtns.Widget)
	h.cacheStatusRow = cacheRow
	cacheGrp.Add(&cacheRow.Widget)
	page.Add(cacheGrp)
	dlg.Add(page)
}

func (h *PreferencesDialogHolder) startIMDbDownload() {
	if h.app.Ratings == nil {
		h.mw.ShowToast("Ratings service unavailable")
		return
	}
	dbPath := h.app.Prefs.Snapshot().ImdbDatabasePath
	h.imdbStatusRow.SetSubtitle("Downloading title.ratings.tsv.gz…")
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 120*time.Second)
		defer cancel()
		rows, err := h.app.Ratings.DownloadAndImportIMDb(ctx, dbPath, state.IMDbDatasetURL)
		h.app.dispatchUI(func() {
			if err != nil {
				h.mw.ShowToast("IMDb sync failed: " + err.Error())
			} else {
				h.mw.ShowToast(fmt.Sprintf("Synced %d IMDb ratings", rows))
			}
			h.Refresh()
		})
	}()
}

func (h *PreferencesDialogHolder) refreshRatingsFields(snap models.Preferences) {
	if h.doubanRow != nil {
		h.doubanRow.SetActive(snap.DoubanEnabled)
	}
	if h.showDoubanBarRow != nil {
		h.showDoubanBarRow.SetActive(snap.ShowDoubanInToolbar)
	}
	if h.imdbAutoRow != nil {
		h.imdbAutoRow.SetActive(snap.IMDbAutoRefresh)
	}
	if h.tmdbKeyRow != nil {
		h.tmdbKeyRow.SetText(snap.TMDBAPIKey)
	}
	if h.tmdbLangRow != nil {
		langs := []string{"en-US", "zh-CN", "ja-JP", "ko-KR", "fr-FR", "de-DE"}
		for i, l := range langs {
			if l == snap.TMDBLanguage {
				h.tmdbLangRow.SetSelected(uint32(i))
				break
			}
		}
	}
	if h.tmdbRegionRow != nil {
		regs := []string{"US", "CN", "JP", "GB", "DE", "CA", "AU"}
		for i, r := range regs {
			if r == snap.TMDBRegion {
				h.tmdbRegionRow.SetSelected(uint32(i))
				break
			}
		}
	}
	if h.doubanEndpointRow != nil {
		h.doubanEndpointRow.SetText(snap.DoubanEndpoint)
	}
	if h.doubanTokenRow != nil {
		h.doubanTokenRow.SetText(snap.DoubanToken)
	}
	if h.doubanBreakerRow != nil {
		now := time.Now().Unix()
		if snap.DoubanBreakerUntilUnix > now {
			rem := time.Duration(snap.DoubanBreakerUntilUnix-now) * time.Second
			h.doubanBreakerRow.SetSubtitle(fmt.Sprintf("Cooling down (%s remaining)", rem.Round(time.Minute)))
		} else {
			h.doubanBreakerRow.SetSubtitle("Ready (zero recent blocks)")
		}
	}
	if h.imdbStatusRow != nil {
		sub := snap.ImdbDatabasePath
		if h.app.Kernel != nil {
			if st, err := h.app.Kernel.GetIMDbStatus(snap.ImdbDatabasePath); err == nil && st.Exists {
				sub = fmt.Sprintf("%d rows · %s", st.RowCount, snap.ImdbDatabasePath)
			}
		}
		if snap.IMDbLastSyncUnix > 0 {
			sub += " · Synced " + time.Unix(snap.IMDbLastSyncUnix, 0).Format("2006-01-02")
		}
		h.imdbStatusRow.SetSubtitle(sub)
	}
	if h.cacheStatusRow != nil && h.app.Kernel != nil && h.app.RatingsCacheHandle != "" {
		if pins, err := h.app.Kernel.ListRatingsPins(h.app.RatingsCacheHandle); err == nil {
			h.cacheStatusRow.SetSubtitle(fmt.Sprintf("%d manual pin(s) preserved", len(pins)))
		}
	}
}
