package ui

import (
	"fmt"
	"os"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type PodcastsView struct {
	Root         *gtk.Box
	app          *AppController
	mw           *MainWindow
	banner       *adw.Banner
	listBox      *gtk.ListBox
	episodeList  *gtk.ListBox
	statusStack  *gtk.Stack
	epShowTitle  *gtk.Label
	epShowSub    *gtk.Label
	shows        []coreabi.PodcastShow
	activeShow   *coreabi.PodcastShow
	subscribeDlg *adw.AlertDialog
	subscribeEnt *gtk.Entry

	onSubscribeURL  func(gtk.Button)
	onSubscribeResp func(adw.AlertDialog, string)
	onRefreshAll    func(gtk.Button)
	onImportRSS     func(gtk.Button)
	onImportOP      func(gtk.Button)
	onBackShows     func(gtk.Button)
	onRefreshShow   func(gtk.Button)
	onUnsubscribe   func(gtk.Button)
	onRowActivated  func(gtk.ListBox, uintptr)
	onEpActivated   func(gtk.ListBox, uintptr)
}

func NewPodcastsView(app *AppController, mw *MainWindow) *PodcastsView {
	v := &PodcastsView{app: app, mw: mw}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	banner := adw.NewBanner("")
	banner.SetRevealed(false)
	v.banner = banner
	root.Append(&banner.Widget)

	bar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	bar.AddCssClass("scena-toolbar-strip")
	hdr := gtk.NewLabel(state.Tr("nav.podcasts", "Podcasts"))
	hdr.AddCssClass("heading")
	hdr.SetEllipsize(pango.EllipsizeEndValue)
	hdr.SetHexpand(true)
	hdr.SetXalign(0)
	bar.Append(&hdr.Widget)

	refreshBtn := gtk.NewButtonFromIconName("view-refresh-symbolic")
	refreshBtn.SetTooltipText("Refresh all HTTPS podcast feeds")
	v.onRefreshAll = func(_ gtk.Button) { v.RefreshRemoteAll() }
	refreshBtn.ConnectClicked(&v.onRefreshAll)
	bar.Append(&refreshBtn.Widget)

	subURLBtn := gtk.NewButtonWithLabel("URL…")
	subURLBtn.SetTooltipText("Subscribe to HTTPS RSS/Atom feed URL")
	subURLBtn.AddCssClass("suggested-action")
	v.onSubscribeURL = func(_ gtk.Button) { v.PromptSubscribeURL() }
	subURLBtn.ConnectClicked(&v.onSubscribeURL)
	bar.Append(&subURLBtn.Widget)

	opmlBtn := gtk.NewButtonWithLabel("OPML…")
	opmlBtn.SetTooltipText("Import OPML subscription file")
	v.onImportOP = func(_ gtk.Button) { v.PromptImportOPML() }
	opmlBtn.ConnectClicked(&v.onImportOP)
	bar.Append(&opmlBtn.Widget)

	rssBtn := gtk.NewButtonWithLabel("RSS…")
	rssBtn.SetTooltipText("Import local RSS/Atom XML file")
	v.onImportRSS = func(_ gtk.Button) { v.PromptImportRSS() }
	rssBtn.ConnectClicked(&v.onImportRSS)
	bar.Append(&rssBtn.Widget)
	root.Append(&bar.Widget)

	stack := gtk.NewStack()
	stack.SetVexpand(true)
	v.statusStack = stack

	// Page 1: Subscribed shows list.
	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	clamp := adw.NewClamp()
	clamp.SetMaximumSize(920)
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

	// Page 2: Episode Picker for selected show with Back, Refresh Feed, and Unsubscribe (P1-11).
	epScroll := gtk.NewScrolledWindow()
	epScroll.SetVexpand(true)
	epClamp := adw.NewClamp()
	epClamp.SetMaximumSize(920)
	epClamp.SetMarginTop(SpaceLG)
	epClamp.SetMarginBottom(SpaceXL)
	epClamp.SetMarginStart(SpaceLG)
	epClamp.SetMarginEnd(SpaceLG)

	epBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	epHead := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	backBtn := gtk.NewButtonFromIconName("go-previous-symbolic")
	backBtn.SetTooltipText("Back to subscribed shows")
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

	rfShowBtn := gtk.NewButtonWithLabel("Refresh Feed")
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
				// Never hijack navigation if user left this show or opened another while refresh was in flight.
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

	unsubBtn := gtk.NewButtonWithLabel("Unsubscribe")
	unsubBtn.AddCssClass("destructive-action")
	v.onUnsubscribe = func(_ gtk.Button) {
		if v.activeShow == nil {
			return
		}
		show := *v.activeShow
		v.mw.ConfirmDestructive(
			"Unsubscribe from "+show.Title+"?",
			"This removes the show from your local podcast subscriptions.",
			"Unsubscribe",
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
		v.mw.PlayInCinema(ep.AudioURL, ep.Title, "", 0)
	}
	epList.ConnectRowActivated(&v.onEpActivated)
	epBox.Append(&epList.Widget)

	epClamp.SetChild(&epBox.Widget)
	epScroll.SetChild(&epClamp.Widget)

	// Page 3: Empty state.
	empty := adw.NewStatusPage()
	empty.SetIconName("audio-input-microphone-symbolic")
	empty.SetTitle("No Podcast Subscriptions")
	empty.SetDescription("Subscribe via an https:// RSS feed URL, or import an RSS/Atom XML or OPML file.")
	ctaBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	ctaBox.SetHalign(gtk.AlignCenterValue)
	ctaURL := gtk.NewButtonWithLabel("Subscribe URL…")
	ctaURL.AddCssClass("pill")
	ctaURL.AddCssClass("suggested-action")
	ctaURL.ConnectClicked(&v.onSubscribeURL)
	ctaRSS := gtk.NewButtonWithLabel("Import RSS XML…")
	ctaRSS.AddCssClass("pill")
	ctaRSS.ConnectClicked(&v.onImportRSS)
	ctaBox.Append(&ctaURL.Widget)
	ctaBox.Append(&ctaRSS.Widget)
	empty.SetChild(&ctaBox.Widget)

	stack.AddNamed(&scroller.Widget, "list")
	stack.AddNamed(&epScroll.Widget, "episodes")
	stack.AddNamed(&empty.Widget, "empty")
	root.Append(&stack.Widget)

	v.Refresh()
	return v
}

func (v *PodcastsView) PromptSubscribeURL() {
	if v.subscribeDlg == nil {
		dlg := adw.NewAlertDialog("Subscribe to Podcast", "Enter an https:// RSS or Atom feed URL:")
		ent := gtk.NewEntry()
		ent.SetPlaceholderText("https://example.com/feed.xml")
		dlg.SetExtraChild(&ent.Widget)
		dlg.AddResponse("cancel", "Cancel")
		dlg.AddResponse("subscribe", "Subscribe")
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
	dlg.SetTitle("Import Podcast RSS/Atom XML")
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
		// Local XML explicitly sets allowLocal=true so file:// enclosures parse cleanly (P1-11).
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
	dlg.SetTitle("Import Podcast OPML")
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

	for {
		child := v.episodeList.GetFirstChild()
		if child == nil {
			break
		}
		v.episodeList.Remove(child)
	}
	if len(show.Episodes) == 0 {
		row := adw.NewActionRow()
		row.SetTitle("No episodes downloaded yet")
		row.SetSubtitle("Click Refresh Feed to fetch episodes from " + show.FeedURL)
		v.episodeList.Append(&row.Widget)
	} else {
		for _, ep := range show.Episodes {
			row := adw.NewActionRow()
			row.SetActivatable(true)
			row.SetTitle(ep.Title)
			meta := []string{}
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
		row.SetSubtitle("Imported from OPML · click to open or refresh episodes")
	} else {
		row.SetSubtitle(fmt.Sprintf("%s · %d episode(s)", show.Author, len(show.Episodes)))
	}
	icon := gtk.NewImageFromIconName("audio-input-microphone-symbolic")
	row.AddPrefix(&icon.Widget)
	arrow := gtk.NewImageFromIconName("go-next-symbolic")
	row.AddSuffix(&arrow.Widget)
	v.listBox.Append(&row.Widget)
}
