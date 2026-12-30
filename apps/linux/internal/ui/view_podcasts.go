package ui

import (
	"encoding/json"
	"encoding/xml"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type itunesSearchResult struct {
	CollectionName string `json:"collectionName"`
	ArtistName     string `json:"artistName"`
	FeedURL        string `json:"feedUrl"`
	ArtworkURL100  string `json:"artworkUrl100"`
}

type PodcastsView struct {
	Root         *gtk.Box
	app          *AppController
	mw           *MainWindow
	banner       *adw.Banner
	listBox      *gtk.ListBox
	episodeList  *gtk.ListBox
	searchList   *gtk.ListBox
	statusStack  *gtk.Stack
	epShowTitle  *gtk.Label
	epShowSub    *gtk.Label
	speedDrop    *gtk.DropDown
	voiceBtn     *gtk.ToggleButton
	covers       *coverCache
	shows        []coreabi.PodcastShow
	searchHits   []itunesSearchResult
	activeShow   *coreabi.PodcastShow
	subscribeDlg *adw.AlertDialog
	subscribeEnt *gtk.Entry
	searchDlg    *adw.AlertDialog
	searchEnt    *gtk.Entry
	notesDlg     *adw.AlertDialog
	suppressSpd  bool

	speedNotify     notifySlot
	onSubscribeURL  func(gtk.Button)
	onSubscribeResp func(adw.AlertDialog, string)
	onSearchDir     func(gtk.Button)
	onSearchResp    func(adw.AlertDialog, string)
	onSearchHit     func(gtk.ListBox, uintptr)
	onRefreshAll    func(gtk.Button)
	onImportRSS     func(gtk.Button)
	onImportOP      func(gtk.Button)
	onExportOP      func(gtk.Button)
	onBackShows     func(gtk.Button)
	onRefreshShow   func(gtk.Button)
	onDownloadEp    func(gtk.Button)
	onShowNotes     func(gtk.Button)
	onVoiceToggle   func(gtk.ToggleButton)
	onUnsubscribe   func(gtk.Button)
	onRowActivated  func(gtk.ListBox, uintptr)
	onEpActivated   func(gtk.ListBox, uintptr)
}

func NewPodcastsView(app *AppController, mw *MainWindow) *PodcastsView {
	v := &PodcastsView{app: app, mw: mw, covers: newCoverCache()}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	banner := adw.NewBanner("")
	banner.SetRevealed(false)
	v.banner = banner
	root.Append(&banner.Widget)

	barScroll := gtk.NewScrolledWindow()
	barScroll.SetPolicy(gtk.PolicyAutomaticValue, gtk.PolicyNeverValue)
	barScroll.SetPropagateNaturalWidth(false)
	bar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	bar.AddCssClass("scena-toolbar-strip")
	hdr := gtk.NewLabel(state.Tr("nav.podcasts", "Podcasts"))
	hdr.AddCssClass("heading")
	hdr.SetEllipsize(pango.EllipsizeEndValue)
	hdr.SetHexpand(true)
	hdr.SetXalign(0)
	hdr.SetVisible(false) // Title already shown in AdwHeaderBar above.
	bar.Append(&hdr.Widget)

	searchBtn := gtk.NewButtonFromIconName("system-search-symbolic")
	searchBtn.SetTooltipText(state.Tr("podcasts.search", "Search iTunes Podcast Directory"))
	setA11yLabel(searchBtn, state.Tr("podcasts.search", "Search podcasts"))
	v.onSearchDir = func(_ gtk.Button) { v.PromptSearchDirectory() }
	searchBtn.ConnectClicked(&v.onSearchDir)
	bar.Append(&searchBtn.Widget)

	refreshBtn := gtk.NewButtonFromIconName("view-refresh-symbolic")
	refreshBtn.SetTooltipText(state.Tr("podcasts.refreshAllFeeds", "Refresh all HTTPS podcast feeds"))
	setA11yLabel(refreshBtn, state.Tr("podcasts.refreshAllFeeds", "Refresh all podcast feeds"))
	v.onRefreshAll = func(_ gtk.Button) { v.RefreshRemoteAll() }
	refreshBtn.ConnectClicked(&v.onRefreshAll)
	bar.Append(&refreshBtn.Widget)

	subURLBtn := gtk.NewButtonWithLabel(state.Tr("podcasts.addFeed", "URL…"))
	subURLBtn.SetTooltipText(state.Tr("podcasts.addFeedTitle", "Subscribe to HTTPS RSS/Atom feed URL"))
	subURLBtn.AddCssClass("suggested-action")
	setA11yLabel(subURLBtn, state.Tr("podcasts.addFeedTitle", "Subscribe URL"))
	v.onSubscribeURL = func(_ gtk.Button) { v.PromptSubscribeURL() }
	subURLBtn.ConnectClicked(&v.onSubscribeURL)
	bar.Append(&subURLBtn.Widget)

	opmlBtn := gtk.NewButtonWithLabel(state.Tr("podcasts.importShort", "OPML…"))
	opmlBtn.SetTooltipText(state.Tr("podcasts.importOPML", "Import OPML subscription file"))
	setA11yLabel(opmlBtn, state.Tr("podcasts.importOPML", "Import OPML"))
	v.onImportOP = func(_ gtk.Button) { v.PromptImportOPML() }
	opmlBtn.ConnectClicked(&v.onImportOP)
	bar.Append(&opmlBtn.Widget)

	expBtn := gtk.NewButtonWithLabel(state.Tr("podcasts.exportShort", "Export…"))
	expBtn.SetTooltipText(state.Tr("podcasts.exportOPML", "Export OPML subscriptions"))
	setA11yLabel(expBtn, state.Tr("podcasts.exportOPML", "Export OPML"))
	v.onExportOP = func(_ gtk.Button) { v.PromptExportOPML() }
	expBtn.ConnectClicked(&v.onExportOP)
	bar.Append(&expBtn.Widget)

	rssBtn := gtk.NewButtonWithLabel("RSS…")
	rssBtn.SetTooltipText(state.Tr("podcasts.importRSSXML", "Import local RSS/Atom XML file"))
	setA11yLabel(rssBtn, state.Tr("podcasts.importRSSXML", "Import RSS XML"))
	v.onImportRSS = func(_ gtk.Button) { v.PromptImportRSS() }
	rssBtn.ConnectClicked(&v.onImportRSS)
	bar.Append(&rssBtn.Widget)
	barScroll.SetChild(&bar.Widget)
	root.Append(&barScroll.Widget)

	stack := gtk.NewStack()
	stack.SetVexpand(true)
	v.statusStack = stack

	// Page 1: Subscribed shows list.
	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	clamp := adw.NewClamp()
	clamp.SetMaximumSize(960)
	clamp.SetMarginTop(SpaceLG)
	clamp.SetMarginBottom(SpaceXL)
	clamp.SetMarginStart(SpaceLG)
	clamp.SetMarginEnd(SpaceLG)

	list := gtk.NewListBox()
	list.AddCssClass("boxed-list")
	list.SetSelectionMode(gtk.SelectionNoneValue)
	list.SetActivateOnSingleClick(true)
	list.SetValign(gtk.AlignStartValue)
	v.listBox = list

	v.onRowActivated = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(v.shows) {
			return
		}
		v.openShowEpisodes(v.shows[idx])
	}
	list.ConnectRowActivated(&v.onRowActivated)
	clamp.SetChild(&list.Widget)
	scroller.SetChild(&clamp.Widget)

	// Page 2: Episode picker with per-show speed, Voice Clarity EQ, download, show notes.
	epScroll := gtk.NewScrolledWindow()
	epScroll.SetVexpand(true)
	epClamp := adw.NewClamp()
	epClamp.SetMaximumSize(960)
	epClamp.SetMarginTop(SpaceLG)
	epClamp.SetMarginBottom(SpaceXL)
	epClamp.SetMarginStart(SpaceLG)
	epClamp.SetMarginEnd(SpaceLG)

	epBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	epHead := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	backBtn := gtk.NewButtonFromIconName("go-previous-symbolic")
	backBtn.SetTooltipText(state.Tr("podcasts.backToShows", "Back to subscribed shows"))
	setA11yLabel(backBtn, state.Tr("podcasts.backToShows", "Back to shows"))
	v.onBackShows = func(_ gtk.Button) {
		v.activeShow = nil
		v.Refresh()
	}
	backBtn.ConnectClicked(&v.onBackShows)
	epHead.Append(&backBtn.Widget)

	epMeta := gtk.NewBox(gtk.OrientationVerticalValue, 2)
	epMeta.SetHexpand(true)
	epTitle := gtk.NewLabel("")
	epTitle.AddCssClass("title-3")
	epTitle.SetXalign(0)
	epSub := gtk.NewLabel("")
	epSub.AddCssClass("caption")
	epSub.AddCssClass("dim-label")
	epSub.SetXalign(0)
	v.epShowTitle = epTitle
	v.epShowSub = epSub
	epMeta.Append(&epTitle.Widget)
	epMeta.Append(&epSub.Widget)
	epHead.Append(&epMeta.Widget)

	speedVals := []float64{1.0, 1.25, 1.5, 1.75, 2.0}
	speedDrop := gtk.NewDropDown(gtk.NewStringList([]string{"1.0x", "1.25x", "1.5x", "1.75x", "2.0x"}), nil)
	speedDrop.SetTooltipText(state.Tr("podcasts.perShowSpeed", "Show Playback Speed"))
	setA11yLabel(speedDrop, state.Tr("podcasts.perShowSpeed", "Show Playback Speed"))
	v.speedDrop = speedDrop
	v.speedNotify.watchUint(&speedDrop.Object, speedDrop.GetSelected, func(sel uint32) {
		if v.suppressSpd || v.activeShow == nil || int(sel) >= len(speedVals) {
			return
		}
		showID := v.activeShow.ID
		sp := speedVals[sel]
		_ = v.app.Prefs.Update(func(p *models.Preferences) {
			if p.PodcastSpeedByShow == nil {
				p.PodcastSpeedByShow = map[string]float64{}
			}
			p.PodcastSpeedByShow[showID] = sp
		})
		v.mw.Cinema.SetSpeed(sp)
	})
	epHead.Append(&speedDrop.Widget)

	voiceBtn := gtk.NewToggleButton()
	voiceBtn.SetLabel(state.Tr("podcasts.voiceClarity", "Voice EQ"))
	voiceBtn.SetTooltipText(state.Tr("podcasts.voiceClarity", "Voice Clarity EQ"))
	voiceBtn.SetActive(app.Prefs.Snapshot().PodcastVoiceClarity)
	setA11yLabel(voiceBtn, state.Tr("podcasts.voiceClarity", "Voice Clarity EQ"))
	v.voiceBtn = voiceBtn
	v.onVoiceToggle = func(b gtk.ToggleButton) {
		on := b.GetActive()
		_ = v.app.Prefs.Update(func(p *models.Preferences) {
			p.PodcastVoiceClarity = on
			p.AudioEQEnabled = on
			if on {
				p.AudioEQPreset = "dialogue"
			}
		})
		v.mw.Cinema.ApplyAudioDSP()
	}
	voiceBtn.ConnectToggled(&v.onVoiceToggle)
	epHead.Append(&voiceBtn.Widget)

	dlBtn := gtk.NewButtonFromIconName("folder-download-symbolic")
	dlBtn.SetTooltipText(state.Tr("podcasts.downloadEpisode", "Download latest episode offline"))
	setA11yLabel(dlBtn, state.Tr("podcasts.downloadEpisode", "Download episode"))
	v.onDownloadEp = func(_ gtk.Button) {
		if v.activeShow != nil && len(v.activeShow.Episodes) > 0 {
			v.downloadEpisodeOffline(v.activeShow.Episodes[0])
		}
	}
	dlBtn.ConnectClicked(&v.onDownloadEp)
	epHead.Append(&dlBtn.Widget)

	notesBtn := gtk.NewButtonFromIconName("dialog-information-symbolic")
	notesBtn.SetTooltipText(state.Tr("podcasts.showNotes", "Show notes"))
	setA11yLabel(notesBtn, state.Tr("podcasts.showNotes", "Show notes"))
	v.onShowNotes = func(_ gtk.Button) {
		if v.activeShow != nil && len(v.activeShow.Episodes) > 0 {
			v.displayShowNotes(v.activeShow.Episodes[0])
		}
	}
	notesBtn.ConnectClicked(&v.onShowNotes)
	epHead.Append(&notesBtn.Widget)

	rfShowBtn := gtk.NewButtonWithLabel(state.Tr("podcasts.refreshFeed", "Refresh"))
	v.onRefreshShow = func(_ gtk.Button) {
		if v.activeShow == nil {
			return
		}
		target := *v.activeShow
		if !strings.HasPrefix(strings.ToLower(target.FeedURL), "https://") || strings.Contains(target.FeedURL, "local.invalid/") {
			v.mw.ShowToast("Local XML feeds cannot be refreshed over HTTPS.")
			return
		}
		v.mw.ShowToast("Refreshing " + target.Title + "…")
		go func() {
			updated, err := v.app.Podcasts.RefreshShowHTTPS(target.FeedURL)
			v.app.dispatchUI(func() {
				if err != nil {
					if !strings.Contains(err.Error(), "no longer subscribed") {
						v.mw.ShowToast("Refresh failed: " + err.Error())
					}
					return
				}
				v.shows = v.app.Podcasts.Shows()
				if v.activeShow != nil && v.activeShow.ID == target.ID {
					v.openShowEpisodes(updated)
				} else {
					v.Refresh()
				}
				v.mw.ShowToast("Updated " + updated.Title)
			})
		}()
	}
	rfShowBtn.ConnectClicked(&v.onRefreshShow)
	epHead.Append(&rfShowBtn.Widget)

	unsubBtn := gtk.NewButtonWithLabel(state.Tr("podcasts.unsubscribe", "Unsubscribe"))
	unsubBtn.AddCssClass("destructive-action")
	v.onUnsubscribe = func(_ gtk.Button) {
		if v.activeShow == nil {
			return
		}
		show := *v.activeShow
		v.mw.ConfirmDestructive(
			state.Tr("podcasts.unsubscribe", "Unsubscribe")+" — "+show.Title,
			show.FeedURL,
			state.Tr("podcasts.unsubscribe", "Unsubscribe"),
			func() {
				removed, err := v.app.Podcasts.RemoveShowByIDOrFeed(show.ID, show.FeedURL)
				if err != nil {
					v.mw.ShowToast("Unsubscribe failed: " + err.Error())
					return
				}
				v.activeShow = nil
				v.Refresh()
				if !removed {
					v.mw.ShowToast(show.Title + " was already removed")
					return
				}
				v.mw.ShowToast("Unsubscribed from " + show.Title)
			},
		)
	}
	unsubBtn.ConnectClicked(&v.onUnsubscribe)
	epHead.Append(&unsubBtn.Widget)
	epBox.Append(&epHead.Widget)

	epList := gtk.NewListBox()
	epList.AddCssClass("boxed-list")
	epList.SetSelectionMode(gtk.SelectionNoneValue)
	epList.SetActivateOnSingleClick(true)
	epList.SetValign(gtk.AlignStartValue)
	v.episodeList = epList
	v.onEpActivated = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 || v.activeShow == nil {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(v.activeShow.Episodes) {
			return
		}
		ep := v.activeShow.Episodes[idx]
		playTarget := ep.AudioURL
		if local := v.localEpisodePath(ep.ID); local != "" {
			playTarget = local
		}
		if spd, ok := v.app.Prefs.Snapshot().PodcastSpeedByShow[v.activeShow.ID]; ok && spd > 0 {
			v.mw.Cinema.SetSpeed(spd)
		}
		art := ""
		if ep.ArtworkURL != nil {
			art = *ep.ArtworkURL
		} else if v.activeShow.ArtworkURL != nil {
			art = *v.activeShow.ArtworkURL
		}
		v.mw.Navigate(models.Route{Kind: "cinema"})
		v.mw.Cinema.OpenMediaWithArtwork(playTarget, ep.Title, "", art, 0)
	}
	epList.ConnectRowActivated(&v.onEpActivated)
	epBox.Append(&epList.Widget)
	epClamp.SetChild(&epBox.Widget)
	epScroll.SetChild(&epClamp.Widget)

	// Page 3: iTunes Search results.
	searchScroll := gtk.NewScrolledWindow()
	searchScroll.SetVexpand(true)
	searchClamp := adw.NewClamp()
	searchClamp.SetMaximumSize(960)
	searchClamp.SetMarginTop(SpaceLG)
	searchClamp.SetMarginBottom(SpaceXL)
	searchClamp.SetMarginStart(SpaceLG)
	searchClamp.SetMarginEnd(SpaceLG)
	searchList := gtk.NewListBox()
	searchList.AddCssClass("boxed-list")
	searchList.SetSelectionMode(gtk.SelectionNoneValue)
	searchList.SetActivateOnSingleClick(true)
	v.searchList = searchList
	v.onSearchHit = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(v.searchHits) {
			return
		}
		hit := v.searchHits[idx]
		if !strings.HasPrefix(strings.ToLower(hit.FeedURL), "https://") {
			v.mw.ShowToast("Feed URL is not HTTPS")
			return
		}
		v.mw.ShowToast("Subscribing to " + hit.CollectionName + "…")
		go func() {
			show, err := v.app.Podcasts.FetchAndSubscribeHTTPS(hit.FeedURL)
			v.app.dispatchUI(func() {
				if err != nil {
					v.mw.ShowToast("Subscribe failed: " + err.Error())
					return
				}
				v.Refresh()
				v.mw.ShowToast("Subscribed to " + show.Title)
			})
		}()
	}
	searchList.ConnectRowActivated(&v.onSearchHit)
	searchClamp.SetChild(&searchList.Widget)
	searchScroll.SetChild(&searchClamp.Widget)

	// Page 4: Empty state.
	empty := adw.NewStatusPage()
	empty.SetIconName("audio-input-microphone-symbolic")
	empty.SetTitle(state.Tr("podcasts.emptyShowsTitle", "No Podcast Subscriptions"))
	empty.SetDescription(state.Tr("podcasts.emptyShowsSubtitle", "Subscribe to an RSS feed, search the directory, or import an OPML file."))
	ctaBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	ctaBox.SetHalign(gtk.AlignCenterValue)
	ctaSearch := gtk.NewButtonWithLabel(state.Tr("podcasts.search", "Search Directory…"))
	ctaSearch.AddCssClass("pill")
	ctaSearch.ConnectClicked(&v.onSearchDir)
	ctaURL := gtk.NewButtonWithLabel(state.Tr("podcasts.addFeed", "Subscribe URL…"))
	ctaURL.AddCssClass("pill")
	ctaURL.AddCssClass("suggested-action")
	ctaURL.ConnectClicked(&v.onSubscribeURL)
	ctaRSS := gtk.NewButtonWithLabel(state.Tr("podcasts.importRSSXML", "Import RSS XML…"))
	ctaRSS.AddCssClass("pill")
	ctaRSS.ConnectClicked(&v.onImportRSS)
	ctaBox.Append(&ctaSearch.Widget)
	ctaBox.Append(&ctaURL.Widget)
	ctaBox.Append(&ctaRSS.Widget)
	empty.SetChild(&ctaBox.Widget)

	stack.AddNamed(&scroller.Widget, "list")
	stack.AddNamed(&epScroll.Widget, "episodes")
	stack.AddNamed(&searchScroll.Widget, "search")
	stack.AddNamed(&empty.Widget, "empty")
	root.Append(&stack.Widget)

	v.Refresh()
	return v
}

func (v *PodcastsView) downloadsDir() string {
	dir := filepath.Join(v.app.Prefs.DataDir(), "podcasts", "downloads")
	_ = os.MkdirAll(dir, 0o700)
	return dir
}

func (v *PodcastsView) localEpisodePath(epID string) string {
	safe := strings.Map(func(r rune) rune {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			return r
		}
		return '_'
	}, epID)
	p := filepath.Join(v.downloadsDir(), safe+".mp3")
	if st, err := os.Stat(p); err == nil && st.Size() > 0 {
		return p
	}
	return ""
}

func (v *PodcastsView) downloadEpisodeOffline(ep coreabi.PodcastEpisode) {
	if !strings.HasPrefix(strings.ToLower(ep.AudioURL), "https://") {
		v.mw.ShowToast("Offline download requires an https:// audio URL")
		return
	}
	safe := strings.Map(func(r rune) rune {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			return r
		}
		return '_'
	}, ep.ID)
	dest := filepath.Join(v.downloadsDir(), safe+".mp3")
	v.mw.ShowToast("Downloading " + ep.Title + "…")
	go func() {
		client := &http.Client{Timeout: 90 * time.Second}
		resp, err := client.Get(ep.AudioURL)
		if err != nil || resp.StatusCode >= 300 {
			if resp != nil {
				_ = resp.Body.Close()
			}
			v.app.dispatchUI(func() { v.mw.ShowToast("Download failed: " + ep.Title) })
			return
		}
		defer resp.Body.Close()
		tmp := dest + ".tmp"
		f, err := os.Create(tmp)
		if err != nil {
			return
		}
		_, copyErr := io.Copy(f, io.LimitReader(resp.Body, 250*1024*1024))
		_ = f.Close()
		if copyErr != nil {
			_ = os.Remove(tmp)
			return
		}
		_ = os.Rename(tmp, dest)
		v.app.dispatchUI(func() {
			v.mw.ShowToast("Downloaded: " + ep.Title)
			if v.activeShow != nil {
				v.openShowEpisodes(*v.activeShow)
			}
		})
	}()
}

func (v *PodcastsView) displayShowNotes(ep coreabi.PodcastEpisode) {
	notes := state.Tr("podcasts.noShowNotes", "No show notes provided.")
	if ep.ShowNotes != nil && strings.TrimSpace(*ep.ShowNotes) != "" {
		notes = *ep.ShowNotes
	} else if strings.TrimSpace(ep.Summary) != "" {
		notes = ep.Summary
	}
	if v.notesDlg == nil {
		dlg := adw.NewAlertDialog(ep.Title, notes)
		dlg.AddResponse("close", state.Tr("library.close", "Close"))
		dlg.SetDefaultResponse("close")
		dlg.SetCloseResponse("close")
		v.notesDlg = dlg
	} else {
		v.notesDlg.SetHeading(ep.Title)
		v.notesDlg.SetBody(notes)
	}
	v.notesDlg.Present(&v.mw.Win.Widget)
}

func (v *PodcastsView) PromptSearchDirectory() {
	if v.searchDlg == nil {
		dlg := adw.NewAlertDialog(state.Tr("podcasts.search", "Search Podcasts"), "Search the Apple Podcasts directory via HTTPS:")
		ent := gtk.NewEntry()
		ent.SetPlaceholderText(state.Tr("podcasts.searchPlaceholder", "Search podcasts…"))
		dlg.SetExtraChild(&ent.Widget)
		dlg.AddResponse("cancel", state.Tr("panel.cancel", "Cancel"))
		dlg.AddResponse("search", state.Tr("podcasts.search", "Search"))
		dlg.SetResponseAppearance("search", adw.ResponseSuggestedValue)
		dlg.SetDefaultResponse("search")
		dlg.SetCloseResponse("cancel")
		v.searchEnt = ent
		v.onSearchResp = func(_ adw.AlertDialog, resp string) {
			if resp != "search" {
				return
			}
			term := strings.TrimSpace(v.searchEnt.GetText())
			if term == "" {
				return
			}
			go v.runITunesSearch(term)
		}
		dlg.ConnectResponse(&v.onSearchResp)
		v.searchDlg = dlg
	}
	v.searchEnt.SetText("")
	v.searchDlg.Present(&v.mw.Win.Widget)
}

func (v *PodcastsView) runITunesSearch(term string) {
	u := "https://itunes.apple.com/search?media=podcast&limit=20&term=" + url.QueryEscape(term)
	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Get(u)
	if err != nil {
		v.app.dispatchUI(func() { v.mw.ShowToast("Search failed: " + err.Error()) })
		return
	}
	defer resp.Body.Close()
	var payload struct {
		Results []itunesSearchResult `json:"results"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 2*1024*1024)).Decode(&payload); err != nil {
		v.app.dispatchUI(func() { v.mw.ShowToast("Search decode failed: " + err.Error()) })
		return
	}
	v.app.dispatchUI(func() {
		for {
			child := v.searchList.GetFirstChild()
			if child == nil {
				break
			}
			v.searchList.Remove(child)
		}
		v.searchHits = payload.Results
		for _, h := range payload.Results {
			row := adw.NewActionRow()
			row.SetActivatable(true)
			row.SetTitle(h.CollectionName)
			row.SetSubtitle(h.ArtistName)
			add := gtk.NewImageFromIconName("list-add-symbolic")
			row.AddSuffix(&add.Widget)
			v.searchList.Append(&row.Widget)
		}
		v.statusStack.SetVisibleChildName("search")
	})
}

func (v *PodcastsView) PromptExportOPML() {
	shows := v.app.Podcasts.Shows()
	if len(shows) == 0 {
		v.mw.ShowToast("No podcast subscriptions to export")
		return
	}
	dlg := gtk.NewFileDialog()
	dlg.SetTitle(state.Tr("podcasts.exportOPML", "Export OPML"))
	dlg.SetInitialName("scena-podcasts.opml")
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := dlg.SaveFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil {
			return
		}
		data := BuildOPML(shows)
		if err := os.WriteFile(f.GetPath(), data, 0o644); err != nil {
			v.mw.ShowToast("Export failed: " + err.Error())
			return
		}
		v.mw.ShowToast(fmt.Sprintf(state.Tr("podcasts.exportedFormat", "Exported %d show(s)"), len(shows)))
	})
	dlg.Save(&v.mw.Win.Window, nil, cb, token)
}

// BuildOPML serializes podcast subscriptions to standard OPML 2.0 XML.
func BuildOPML(shows []coreabi.PodcastShow) []byte {
	type opmlOutline struct {
		Text    string `xml:"text,attr"`
		Type    string `xml:"type,attr"`
		XMLURL  string `xml:"xmlUrl,attr"`
		HTMLURL string `xml:"htmlUrl,attr,omitempty"`
	}
	type opmlDoc struct {
		XMLName xml.Name `xml:"opml"`
		Version string   `xml:"version,attr"`
		Title   string   `xml:"head>title"`
		Items   []opmlOutline `xml:"body>outline"`
	}
	doc := opmlDoc{Version: "2.0", Title: "Scena Podcasts"}
	for _, s := range shows {
		html := ""
		if s.WebsiteURL != nil {
			html = *s.WebsiteURL
		}
		doc.Items = append(doc.Items, opmlOutline{
			Text: s.Title, Type: "rss", XMLURL: s.FeedURL, HTMLURL: html,
		})
	}
	out, _ := xml.MarshalIndent(doc, "", "  ")
	return append([]byte(xml.Header), out...)
}

func (v *PodcastsView) PromptSubscribeURL() {
	if v.subscribeDlg == nil {
		dlg := adw.NewAlertDialog(state.Tr("podcasts.addFeedTitle", "Subscribe to Podcast"), "Enter an https:// RSS or Atom feed URL:")
		ent := gtk.NewEntry()
		ent.SetPlaceholderText(state.Tr("podcasts.feedURLPlaceholder", "https://example.com/feed.xml"))
		dlg.SetExtraChild(&ent.Widget)
		dlg.AddResponse("cancel", state.Tr("panel.cancel", "Cancel"))
		dlg.AddResponse("subscribe", state.Tr("podcasts.addFeed", "Subscribe"))
		dlg.SetResponseAppearance("subscribe", adw.ResponseSuggestedValue)
		dlg.SetDefaultResponse("subscribe")
		dlg.SetCloseResponse("cancel")
		v.subscribeEnt = ent
		v.onSubscribeResp = func(_ adw.AlertDialog, resp string) {
			if resp != "subscribe" {
				return
			}
			feedURL := strings.TrimSpace(v.subscribeEnt.GetText())
			if !strings.HasPrefix(strings.ToLower(feedURL), "https://") {
				v.mw.ShowToast("Feed URL must start with https://")
				return
			}
			v.mw.ShowToast("Fetching feed…")
			go func() {
				show, err := v.app.Podcasts.FetchAndSubscribeHTTPS(feedURL)
				v.app.dispatchUI(func() {
					if err != nil {
						v.mw.ShowToast("Subscribe failed: " + err.Error())
						return
					}
					v.Refresh()
					v.mw.ShowToast("Subscribed to " + show.Title)
				})
			}()
		}
		dlg.ConnectResponse(&v.onSubscribeResp)
		v.subscribeDlg = dlg
	}
	v.subscribeEnt.SetText("")
	v.subscribeDlg.Present(&v.mw.Win.Widget)
}

func (v *PodcastsView) PromptImportRSS() {
	dlg := gtk.NewFileDialog()
	dlg.SetTitle(state.Tr("podcasts.importRSSXML", "Import Podcast RSS/Atom XML"))
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := dlg.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil {
			return
		}
		path := f.GetPath()
		raw, err := os.ReadFile(path)
		if err != nil {
			v.mw.ShowToast("Read failed: " + err.Error())
			return
		}
		synthURL := state.LocalFeedSyntheticURL(path, raw)
		show, err := v.app.Podcasts.AddFeedBytes(raw, synthURL, true)
		if err != nil {
			v.mw.ShowToast("Feed import failed: " + err.Error())
			return
		}
		v.Refresh()
		v.mw.ShowToast("Subscribed to " + show.Title)
	})
	dlg.Open(&v.mw.Win.Window, nil, cb, token)
}

func (v *PodcastsView) PromptImportOPML() {
	dlg := gtk.NewFileDialog()
	dlg.SetTitle(state.Tr("podcasts.importOPML", "Import Podcast OPML"))
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := dlg.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil {
			return
		}
		raw, err := os.ReadFile(f.GetPath())
		if err != nil {
			v.mw.ShowToast("Read failed: " + err.Error())
			return
		}
		subs, added, err := v.app.Podcasts.ImportOPMLBytes(raw)
		if err != nil {
			v.mw.ShowToast("OPML import failed: " + err.Error())
			return
		}
		v.Refresh()
		v.mw.ShowToast(fmt.Sprintf("Imported %d new of %d OPML subscription(s); refreshing feeds…", added, len(subs)))
		v.RefreshRemoteAll()
	})
	dlg.Open(&v.mw.Win.Window, nil, cb, token)
}

func (v *PodcastsView) RefreshRemoteAll() {
	shows := v.app.Podcasts.Shows()
	if len(shows) == 0 {
		return
	}
	go func() {
		updated, failed := v.app.Podcasts.RefreshRemoteFeeds(shows)
		v.app.dispatchUI(func() {
			v.Refresh()
			if len(failed) > 0 {
				v.mw.ShowToast(fmt.Sprintf("Refreshed %d feed(s), %d failed", updated, len(failed)))
			} else if updated > 0 {
				v.mw.ShowToast(fmt.Sprintf("Refreshed %d podcast feed(s)", updated))
			}
		})
	}()
}

func (v *PodcastsView) openShowEpisodes(show coreabi.PodcastShow) {
	cp := show
	v.activeShow = &cp
	v.epShowTitle.SetText(show.Title)
	sub := show.Author
	if sub == "" {
		sub = show.FeedURL
	}
	v.epShowSub.SetText(fmt.Sprintf("%s · %d episode(s)", sub, len(show.Episodes)))

	v.suppressSpd = true
	speedVals := []float64{1.0, 1.25, 1.5, 1.75, 2.0}
	sel := uint32(0)
	if saved, ok := v.app.Prefs.Snapshot().PodcastSpeedByShow[show.ID]; ok {
		for i, sv := range speedVals {
			if sv == saved {
				sel = uint32(i)
				break
			}
		}
	}
	v.speedDrop.SetSelected(sel)
	v.suppressSpd = false

	for {
		child := v.episodeList.GetFirstChild()
		if child == nil {
			break
		}
		v.episodeList.Remove(child)
	}
	if len(show.Episodes) == 0 {
		row := adw.NewActionRow()
		row.SetTitle(state.Tr("podcasts.noDownloadsYet", "No episodes downloaded yet"))
		row.SetSubtitle(state.Tr("podcasts.refreshToFetch", "Click Refresh Feed to fetch episodes"))
		v.episodeList.Append(&row.Widget)
	} else {
		for _, ep := range show.Episodes {
			row := adw.NewActionRow()
			row.SetActivatable(true)
			row.SetTitle(ep.Title)
			meta := []string{}
			if v.localEpisodePath(ep.ID) != "" {
				meta = append(meta, state.Tr("podcasts.filterDownloaded", "Downloaded"))
			}
			if ep.PubDateISO != nil && *ep.PubDateISO != "" {
				meta = append(meta, strings.Split(*ep.PubDateISO, "T")[0])
			}
			if ep.Duration != nil && *ep.Duration > 0 {
				meta = append(meta, formatClock(*ep.Duration))
			}
			if len(meta) == 0 {
				meta = append(meta, ep.Summary)
			}
			row.SetSubtitle(strings.Join(meta, " · "))

			artURL := ""
			if ep.ArtworkURL != nil {
				artURL = *ep.ArtworkURL
			} else if show.ArtworkURL != nil {
				artURL = *show.ArtworkURL
			}
			if artURL != "" {
				if local := v.covers.resolveLocal(artURL, nil); local != "" {
					if tex, err := gdk.NewTextureFromFilename(local); err == nil && tex != nil {
						img := gtk.NewImageFromPaintable(tex)
						img.SetPixelSize(38)
						img.SetValign(gtk.AlignCenterValue)
						tex.Unref()
						row.AddPrefix(&img.Widget)
					}
				}
			}

			playIcon := gtk.NewImageFromIconName("media-playback-start-symbolic")
			row.AddSuffix(&playIcon.Widget)
			v.episodeList.Append(&row.Widget)
		}
	}
	v.statusStack.SetVisibleChildName("episodes")
}

func (v *PodcastsView) Refresh() {
	if errText := v.app.Podcasts.CorruptError(); errText != "" {
		v.banner.SetTitle(errText)
		v.banner.SetRevealed(true)
	} else {
		v.banner.SetRevealed(false)
	}
	for {
		child := v.listBox.GetFirstChild()
		if child == nil {
			break
		}
		v.listBox.Remove(child)
	}
	v.shows = v.app.Podcasts.Shows()
	if len(v.shows) == 0 {
		v.activeShow = nil
		v.statusStack.SetVisibleChildName("empty")
		return
	}
	if v.activeShow != nil {
		for _, s := range v.shows {
			if s.ID == v.activeShow.ID {
				v.openShowEpisodes(s)
				return
			}
		}
		v.activeShow = nil
	}
	for _, s := range v.shows {
		v.appendShowRow(s)
	}
	v.statusStack.SetVisibleChildName("list")
}

func (v *PodcastsView) appendShowRow(show coreabi.PodcastShow) {
	row := adw.NewActionRow()
	row.SetActivatable(true)
	row.SetTitle(show.Title)
	if len(show.Episodes) == 0 && strings.HasPrefix(strings.ToLower(show.FeedURL), "https://") && !strings.Contains(show.FeedURL, "local.invalid/") {
		row.SetSubtitle(state.Tr("podcasts.opmlImportedHint", "Imported from OPML · click to open or refresh episodes"))
	} else {
		row.SetSubtitle(fmt.Sprintf("%s · %d episode(s)", show.Author, len(show.Episodes)))
	}
	if show.ArtworkURL != nil && *show.ArtworkURL != "" {
		if local := v.covers.resolveLocal(*show.ArtworkURL, nil); local != "" {
			if tex, err := gdk.NewTextureFromFilename(local); err == nil && tex != nil {
				img := gtk.NewImageFromPaintable(tex)
				img.SetPixelSize(40)
				img.SetValign(gtk.AlignCenterValue)
				tex.Unref()
				row.AddPrefix(&img.Widget)
			}
		}
	} else {
		icon := gtk.NewImageFromIconName("audio-input-microphone-symbolic")
		row.AddPrefix(&icon.Widget)
	}
	arrow := gtk.NewImageFromIconName("go-next-symbolic")
	row.AddSuffix(&arrow.Widget)
	v.listBox.Append(&row.Widget)
}
