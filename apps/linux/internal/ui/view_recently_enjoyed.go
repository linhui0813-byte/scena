package ui

import (
	"fmt"
	"path/filepath"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type coverSlotWidgets struct {
	pic  *gtk.Picture
	icon *gtk.Image
}

type RecentlyEnjoyedView struct {
	Root             *gtk.Box
	app              *AppController
	mw               *MainWindow
	flow             *gtk.FlowBox
	statusStack      *gtk.Stack
	searchEntry      *gtk.SearchEntry
	covers           *coverCache
	coverSlots       map[string]coverSlotWidgets
	displayedEntries []coreabi.WatchHistoryEntry
	selectedEntryID  string
	filter           string
	query            string
	filterBs         []*gtk.Button

	onSearch         func(gtk.SearchEntry)
	onAll            func(gtk.Button)
	onWatch          func(gtk.Button)
	onListen         func(gtk.Button)
	onRead           func(gtk.Button)
	onRemoveOne      func(gtk.Button)
	onHideOne        func(gtk.Button)
	onRevealOne      func(gtk.Button)
	onClear          func(gtk.Button)
	onChildActivated func(gtk.FlowBox, uintptr)
}

func NewRecentlyEnjoyedView(app *AppController, mw *MainWindow) *RecentlyEnjoyedView {
	v := &RecentlyEnjoyedView{
		app:        app,
		mw:         mw,
		covers:     newCoverCache(),
		coverSlots: map[string]coverSlotWidgets{},
		filter:     "all",
	}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	barScroll := gtk.NewScrolledWindow()
	barScroll.SetPolicy(gtk.PolicyAutomaticValue, gtk.PolicyNeverValue)
	barScroll.SetPropagateNaturalWidth(false)
	bar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	bar.AddCssClass("scena-toolbar-strip")

	btnAll := gtk.NewButtonWithLabel(state.Tr("history.filterAll", "All"))
	btnWatch := gtk.NewButtonWithLabel(state.Tr("history.filterVideo", "Watch"))
	btnListen := gtk.NewButtonWithLabel(state.Tr("history.filterAudio", "Listen"))
	btnRead := gtk.NewButtonWithLabel(state.Tr("history.filterReading", "Read"))
	v.filterBs = []*gtk.Button{btnAll, btnWatch, btnListen, btnRead}
	btnAll.AddCssClass("suggested-action")
	btnWatch.AddCssClass("flat")
	btnListen.AddCssClass("flat")
	btnRead.AddCssClass("flat")
	v.onAll = func(_ gtk.Button) { v.setFilter("all", 0) }
	v.onWatch = func(_ gtk.Button) { v.setFilter("watching", 1) }
	v.onListen = func(_ gtk.Button) { v.setFilter("listening", 2) }
	v.onRead = func(_ gtk.Button) { v.setFilter("reading", 3) }
	btnAll.ConnectClicked(&v.onAll)
	btnWatch.ConnectClicked(&v.onWatch)
	btnListen.ConnectClicked(&v.onListen)
	btnRead.ConnectClicked(&v.onRead)
	bar.Append(&btnAll.Widget)
	bar.Append(&btnWatch.Widget)
	bar.Append(&btnListen.Widget)
	bar.Append(&btnRead.Widget)

	spacer := gtk.NewBox(gtk.OrientationHorizontalValue, 0)
	spacer.SetHexpand(true)
	bar.Append(&spacer.Widget)

	search := gtk.NewSearchEntry()
	search.SetPlaceholderText(state.Tr("history.searchPlaceholder", "Search…"))
	search.SetWidthChars(8)
	search.SetMaxWidthChars(14)
	setA11yLabel(search, state.Tr("a11y.searchHistory", "Search history"))
	v.searchEntry = search
	v.onSearch = func(e gtk.SearchEntry) {
		v.query = strings.ToLower(strings.TrimSpace(e.GetText()))
		v.Refresh()
	}
	search.ConnectSearchChanged(&v.onSearch)
	bar.Append(&search.Widget)

	rmOneBtn := gtk.NewButtonFromIconName("list-remove-symbolic")
	rmOneBtn.SetTooltipText(state.Tr("alert.removeFromHistory", "Remove latest/selected item"))
	setA11yLabel(rmOneBtn, state.Tr("alert.removeFromHistory", "Remove selected history item"))
	rmOneBtn.AddCssClass("flat")
	v.onRemoveOne = func(_ gtk.Button) {
		if target := v.activeHistoryEntry(); target != nil {
			_ = v.app.History.Remove(target.ID)
			v.selectedEntryID = ""
			v.Refresh()
			v.mw.ShowToast("Removed " + target.Title)
		}
	}
	rmOneBtn.ConnectClicked(&v.onRemoveOne)
	bar.Append(&rmOneBtn.Widget)

	hideBtn := gtk.NewButtonFromIconName("view-conceal-symbolic")
	hideBtn.SetTooltipText(state.Tr("library.hideFolder", "Hide item folder"))
	setA11yLabel(hideBtn, state.Tr("library.hideFolder", "Hide item folder"))
	hideBtn.AddCssClass("flat")
	v.onHideOne = func(_ gtk.Button) {
		if target := v.activeHistoryEntry(); target != nil && target.SourceKind == "local" {
			_ = v.app.History.AddHiddenFolder(filepath.Dir(target.ResumeTarget))
			v.mw.LocalMedia.Refresh()
			v.mw.ShowToast("Hidden folder: " + filepath.Dir(target.ResumeTarget))
		} else {
			v.mw.ShowToast("Select a local media item to hide its folder")
		}
	}
	hideBtn.ConnectClicked(&v.onHideOne)
	bar.Append(&hideBtn.Widget)

	revealBtn := gtk.NewButtonFromIconName("folder-open-symbolic")
	revealBtn.SetTooltipText(state.Tr("action.openInDefaultApp", "Reveal item folder"))
	setA11yLabel(revealBtn, state.Tr("action.openInDefaultApp", "Reveal item folder"))
	revealBtn.AddCssClass("flat")
	v.onRevealOne = func(_ gtk.Button) {
		target := v.activeHistoryEntry()
		if target == nil || target.SourceKind != "local" {
			v.mw.ShowToast("Select a local media item to reveal")
			return
		}
		uri := "file://" + filepath.Dir(target.ResumeTarget)
		launcher := gtk.NewUriLauncher(uri)
		cb, token := registerAsyncCallback(func(resPtr uintptr) {
			ok, err := launcher.LaunchFinish(wrapAsyncResult(resPtr))
			if err != nil || !ok {
				v.mw.ShowToast("Reveal folder failed")
			}
		})
		launcher.Launch(&v.mw.Win.Window, nil, cb, token)
	}
	revealBtn.ConnectClicked(&v.onRevealOne)
	bar.Append(&revealBtn.Widget)

	clearBtn := gtk.NewButtonFromIconName("user-trash-symbolic")
	clearBtn.SetTooltipText(state.Tr("a11y.clearAllHistory", "Clear watch history"))
	setA11yLabel(clearBtn, state.Tr("a11y.clearAllHistory", "Clear watch history"))
	clearBtn.AddCssClass("flat")
	v.onClear = func(_ gtk.Button) {
		if len(v.app.History.Entries()) == 0 {
			return
		}
		v.mw.ConfirmDestructive(
			state.Tr("settings.clearHistoryConfirmTitle", "Clear Watch History?"),
			state.Tr("settings.clearHistoryConfirmMessage", "All Recently Enjoyed items will be removed from local history."),
			state.Tr("settings.clearHistoryAction", "Clear History"),
			func() {
				if err := v.app.History.Clear(); err != nil {
					v.mw.ShowToast("Failed to clear history: " + err.Error())
					return
				}
				v.Refresh()
			},
		)
	}
	clearBtn.ConnectClicked(&v.onClear)
	bar.Append(&clearBtn.Widget)
	barScroll.SetChild(&bar.Widget)
	root.Append(&barScroll.Widget)

	stack := gtk.NewStack()
	stack.SetVexpand(true)
	v.statusStack = stack

	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	scroller.SetPolicy(gtk.PolicyNeverValue, gtk.PolicyAutomaticValue)

	clamp := adw.NewClamp()
	clamp.SetMaximumSize(1180)
	clamp.SetMarginTop(SpaceMD)
	clamp.SetMarginBottom(SpaceLG)
	clamp.SetMarginStart(SpaceMD)
	clamp.SetMarginEnd(SpaceMD)

	container := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	heroTitle := gtk.NewLabel(state.Tr("nav.continueWatching", "Continue Watching & Listening"))
	heroTitle.SetXalign(0)
	heroTitle.AddCssClass("title-2")
	container.Append(&heroTitle.Widget)

	heroSub := gtk.NewLabel(state.Tr("nav.crossChannelLibrary", "Mixed-aspect uniform-slot cards synchronized through Scena's shared Rust core."))
	heroSub.SetXalign(0)
	heroSub.SetWrap(true)
	heroSub.AddCssClass("dim-label")
	container.Append(&heroSub.Widget)

	flow := gtk.NewFlowBox()
	flow.SetSelectionMode(gtk.SelectionNoneValue)
	flow.SetActivateOnSingleClick(true)
	flow.SetColumnSpacing(SpaceMD)
	flow.SetRowSpacing(SpaceMD)
	flow.SetMinChildrenPerLine(1)
	flow.SetMaxChildrenPerLine(3)
	flow.SetHomogeneous(true)
	flow.SetValign(gtk.AlignStartValue)
	setA11yLabel(flow, state.Tr("a11y.recentlyEnjoyedItems", "Recently enjoyed items"))
	v.flow = flow

	v.onChildActivated = func(_ gtk.FlowBox, childPtr uintptr) {
		if childPtr == 0 {
			return
		}
		child := gtk.FlowBoxChildNewFromInternalPtr(childPtr)
		if child == nil {
			return
		}
		idx := int(child.GetIndex())
		if idx < 0 || idx >= len(v.displayedEntries) {
			return
		}
		entry := v.displayedEntries[idx]
		v.selectedEntryID = entry.ID
		v.resumeEntry(entry)
	}
	flow.ConnectChildActivated(&v.onChildActivated)

	container.Append(&flow.Widget)
	clamp.SetChild(&container.Widget)
	scroller.SetChild(&clamp.Widget)

	empty := adw.NewStatusPage()
	empty.SetIconName("document-open-recent-symbolic")
	empty.SetTitle(state.Tr("history.emptyTitle", "Nothing Matches Yet"))
	empty.SetDescription(state.Tr("history.emptySubtitle", "Try clearing your search filter, or open a video file or streaming channel."))

	stack.AddNamed(&scroller.Widget, "grid")
	stack.AddNamed(&empty.Widget, "empty")
	root.Append(&stack.Widget)

	v.Refresh()
	return v
}

func (v *RecentlyEnjoyedView) FocusSearch() {
	if v.searchEntry != nil {
		v.searchEntry.GrabFocus()
	}
}

func (v *RecentlyEnjoyedView) activeHistoryEntry() *coreabi.WatchHistoryEntry {
	for i := range v.displayedEntries {
		if v.displayedEntries[i].ID == v.selectedEntryID {
			return &v.displayedEntries[i]
		}
	}
	if len(v.displayedEntries) > 0 {
		return &v.displayedEntries[0]
	}
	return nil
}

func (v *RecentlyEnjoyedView) setFilter(f string, activeIdx int) {
	v.filter = f
	for i, b := range v.filterBs {
		if i == activeIdx {
			b.RemoveCssClass("flat")
			b.AddCssClass("suggested-action")
		} else {
			b.RemoveCssClass("suggested-action")
			b.AddCssClass("flat")
		}
	}
	v.Refresh()
}

func (v *RecentlyEnjoyedView) Refresh() {
	for _, ws := range v.coverSlots {
		if ws.pic != nil {
			var empty *gdk.MemoryTexture
			ws.pic.SetPaintable(empty)
			ws.pic.Unref()
		}
		if ws.icon != nil {
			ws.icon.Unref()
		}
	}
	v.coverSlots = map[string]coverSlotWidgets{}
	for {
		child := v.flow.GetFirstChild()
		if child == nil {
			break
		}
		v.flow.Remove(child)
	}
	v.displayedEntries = nil

	entries := v.app.History.Entries()
	shown := 0
	for _, entry := range entries {
		cat := state.EntryCategory(entry)
		if v.filter != "all" && cat != v.filter {
			continue
		}
		if v.query != "" {
			sub := ""
			if entry.Subtitle != nil {
				sub = *entry.Subtitle
			}
			if !strings.Contains(strings.ToLower(entry.Title), v.query) && !strings.Contains(strings.ToLower(sub), v.query) {
				continue
			}
		}
		v.displayedEntries = append(v.displayedEntries, entry)
		v.appendCard(entry, shown)
		shown++
	}

	if shown == 0 {
		v.statusStack.SetVisibleChildName("empty")
	} else {
		v.statusStack.SetVisibleChildName("grid")
	}
}

func (v *RecentlyEnjoyedView) appendCard(entry coreabi.WatchHistoryEntry, idx int) {
	card := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	card.AddCssClass("scena-media-card")
	card.SetValign(gtk.AlignStartValue)
	setA11yLabel(card, entry.Title)

	aspectFrame := gtk.NewAspectFrame(0.5, 0.5, 16.0/10.0, false)
	aspectFrame.SetObeyChild(false)
	aspectFrame.SetHexpand(true)
	aspectFrame.SetValign(gtk.AlignStartValue)
	overlay := gtk.NewOverlay()
	overlay.SetOverflow(gtk.OverflowHiddenValue)
	slot := gtk.NewBox(gtk.OrientationVerticalValue, SpaceXS)
	switch idx % 3 {
	case 1:
		slot.AddCssClass("scena-poster-slot-alt")
	case 2:
		slot.AddCssClass("scena-poster-slot-warm")
	default:
		slot.AddCssClass("scena-poster-slot")
	}
	slot.SetValign(gtk.AlignFillValue)
	slot.SetHexpand(true)
	slot.SetVexpand(true)

	iconName := "video-x-generic-symbolic"
	aspectText := "16:9"
	if entry.CoverAspect != nil {
		switch *entry.CoverAspect {
		case "poster":
			aspectText = "2:3"
			iconName = "applications-multimedia-symbolic"
		case "square":
			aspectText = "1:1"
			iconName = "audio-x-generic-symbolic"
		default:
			aspectText = "16:9"
		}
	}

	pic := gtk.NewPicture()
	pic.AddCssClass("scena-cover-image")
	pic.SetCanShrink(true)
	pic.SetHexpand(true)
	pic.SetVexpand(true)
	pic.SetContentFit(gtk.ContentFitCoverValue)
	pic.SetVisible(false)

	artIcon := gtk.NewImageFromIconName(iconName)
	artIcon.SetPixelSize(40)
	artIcon.SetOpacity(0.55)
	artIcon.SetVexpand(true)
	artIcon.SetValign(gtk.AlignCenterValue)

	slot.Append(&pic.Widget)
	slot.Append(&artIcon.Widget)
	pic.Ref()
	artIcon.Ref()
	v.coverSlots[entry.ID] = coverSlotWidgets{pic: pic, icon: artIcon}

	if entry.ArtworkPathOrURL != nil && *entry.ArtworkPathOrURL != "" {
		entryID := entry.ID
		referer := ""
		if v.app.Kernel != nil && entry.SourceKind == "webChannel" {
			if ch := v.app.Catalog.FindByPluginID(entry.SourcePluginID); ch != nil {
				selRegion := v.app.Prefs.GetSelectedRegion(ch.PluginID(), ch.Descriptor.DefaultRegionID)
				if cov, err := v.app.Kernel.ResolveCover(&ch.Descriptor, entry.ResumeTarget, "channelOrigin", selRegion); err == nil && cov.RefererURL != nil {
					referer = *cov.RefererURL
				}
			}
		}
		localPath := v.covers.resolveLocalWithReferer(*entry.ArtworkPathOrURL, referer, func(fetchedPath string) {
			v.app.dispatchUI(func() {
				v.applyCoverInPlace(entryID, fetchedPath)
			})
		})
		if localPath != "" {
			v.applyCoverInPlace(entryID, localPath)
		}
	}

	overlay.SetChild(&slot.Widget)

	chipBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	chipBox.SetHalign(gtk.AlignStartValue)
	chipBox.SetValign(gtk.AlignStartValue)
	chipBox.SetMarginTop(SpaceSM)
	chipBox.SetMarginStart(SpaceSM)
	chip := gtk.NewLabel(aspectText)
	chip.AddCssClass("scena-chip-badge")
	chipBox.Append(&chip.Widget)
	overlay.AddOverlay(&chipBox.Widget)

	if entry.CoverProvenance != nil && *entry.CoverProvenance != "" {
		provBox := gtk.NewBox(gtk.OrientationHorizontalValue, 0)
		provBox.SetHalign(gtk.AlignStartValue)
		provBox.SetValign(gtk.AlignEndValue)
		provBox.SetMarginBottom(SpaceSM)
		provBox.SetMarginStart(SpaceSM)
		prov := gtk.NewLabel(strings.ReplaceAll(*entry.CoverProvenance, "_", " "))
		prov.AddCssClass("scena-chip-badge")
		provBox.Append(&prov.Widget)
		overlay.AddOverlay(&provBox.Widget)
	}

	if entry.IMDbRating != nil {
		rBox := gtk.NewBox(gtk.OrientationHorizontalValue, 0)
		rBox.SetHalign(gtk.AlignEndValue)
		rBox.SetValign(gtk.AlignStartValue)
		rBox.SetMarginTop(SpaceSM)
		rBox.SetMarginEnd(SpaceSM)
		rLbl := gtk.NewLabel(fmt.Sprintf("IMDb %.1f", *entry.IMDbRating))
		rLbl.AddCssClass("scena-rating-badge")
		rLbl.AddCssClass("numeric")
		rBox.Append(&rLbl.Widget)
		overlay.AddOverlay(&rBox.Widget)
	}

	aspectFrame.SetChild(&overlay.Widget)
	card.Append(&aspectFrame.Widget)

	title := gtk.NewLabel(entry.Title)
	title.SetXalign(0)
	title.SetEllipsize(pango.EllipsizeEndValue)
	title.AddCssClass("heading")
	card.Append(&title.Widget)

	subText := entry.SourceKind
	if entry.Subtitle != nil && *entry.Subtitle != "" {
		subText = *entry.Subtitle
	}
	lowSub := strings.ToLower(subText)
	if entry.SourceKind == "local" {
		if !strings.Contains(lowSub, "local") {
			subText += " · " + state.Tr("availability.localMedia", "Local")
		}
	} else if ch := v.app.Catalog.FindByPluginID(entry.SourcePluginID); ch != nil {
		if !strings.Contains(lowSub, strings.ToLower(ch.Name())) {
			subText += " · " + ch.Name()
		}
	}
	sub := gtk.NewLabel(subText)
	sub.SetXalign(0)
	sub.SetEllipsize(pango.EllipsizeEndValue)
	sub.AddCssClass("caption")
	sub.AddCssClass("dim-label")
	card.Append(&sub.Widget)

	if entry.PositionSeconds != nil && entry.DurationSeconds != nil && *entry.DurationSeconds > 0 {
		frac := *entry.PositionSeconds / *entry.DurationSeconds
		if frac < 0 {
			frac = 0
		}
		if frac > 1 {
			frac = 1
		}
		pb := gtk.NewProgressBar()
		pb.SetFraction(frac)
		card.Append(&pb.Widget)
	}

	pill := gtk.NewLabel(state.Tr("history.resume", "Resume"))
	pill.AddCssClass("scena-resume-pill")
	pill.SetHalign(gtk.AlignFillValue)
	card.Append(&pill.Widget)

	v.flow.Insert(&card.Widget, -1)
}

func (v *RecentlyEnjoyedView) applyCoverInPlace(entryID, localPath string) {
	widgets, ok := v.coverSlots[entryID]
	if !ok || widgets.pic == nil || localPath == "" {
		return
	}
	tex, err := gdk.NewTextureFromFilename(localPath)
	if err != nil || tex == nil {
		return
	}
	widgets.pic.SetPaintable(tex)
	tex.Unref()
	widgets.pic.SetVisible(true)
	if widgets.icon != nil {
		widgets.icon.SetVisible(false)
	}
}

func (v *RecentlyEnjoyedView) resumeEntry(entry coreabi.WatchHistoryEntry) {
	if entry.SourceKind == "webChannel" {
		if ch := v.app.Catalog.FindByPluginID(entry.SourcePluginID); ch != nil {
			v.mw.OpenChannelAtURL(ch.Slug, entry.ResumeTarget)
			return
		}
	}
	if strings.HasPrefix(entry.ResumeTarget, "demo://") {
		v.mw.Navigate(models.Route{Kind: "cinema"})
		v.mw.ShowToast("Open a local media file to play " + entry.Title)
		return
	}
	seek := 0.0
	if entry.PositionSeconds != nil && *entry.PositionSeconds > 0 {
		seek = *entry.PositionSeconds
	}
	art := ""
	if entry.ArtworkPathOrURL != nil {
		art = *entry.ArtworkPathOrURL
	}
	v.mw.Navigate(models.Route{Kind: "cinema"})
	v.mw.Cinema.OpenMediaWithArtwork(entry.ResumeTarget, entry.Title, "", art, seek)
}
