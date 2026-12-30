package ui

import (
	"fmt"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type LocalMediaView struct {
	Root            *gtk.Box
	app             *AppController
	mw              *MainWindow
	searchEntry     *gtk.SearchEntry
	folderList      *gtk.ListBox
	folderSection   *gtk.Box
	listBox         *gtk.ListBox
	statusStack     *gtk.Stack
	tabButtons      []*gtk.Button
	tabFilter       string
	query           string
	folders         []string
	allItems        []models.LocalMediaItem
	items           []models.LocalMediaItem
	scanGen         atomic.Uint64
	fixMatchDlg     *adw.AlertDialog
	fixTarget       *models.LocalMediaItem
	fixIMDbEnt      *gtk.Entry
	fixDoubanEnt    *gtk.Entry
	fixScoreEnt     *gtk.Entry
	onFixResp       func(adw.AlertDialog, string)
	onTabAll        func(gtk.Button)
	onTabMovies     func(gtk.Button)
	onTabTV         func(gtk.Button)
	onTabAudio      func(gtk.Button)
	onSearch        func(gtk.SearchEntry)
	onAdd           func(gtk.Button)
	onRescan        func(gtk.Button)
	onFixMatch      func(gtk.Button)
	onRowActivated  func(gtk.ListBox, uintptr)
	onFolderClicked func(gtk.ListBox, uintptr)
}

func NewLocalMediaView(app *AppController, mw *MainWindow) *LocalMediaView {
	v := &LocalMediaView{app: app, mw: mw, tabFilter: "all"}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	barScroll := gtk.NewScrolledWindow()
	barScroll.SetPolicy(gtk.PolicyAutomaticValue, gtk.PolicyNeverValue)
	barScroll.SetPropagateNaturalWidth(false)
	bar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	bar.AddCssClass("scena-toolbar-strip")
	hdr := gtk.NewLabel(state.Tr("nav.localMedia", "Local Media"))
	hdr.AddCssClass("heading")
	hdr.SetEllipsize(pango.EllipsizeEndValue)
	hdr.SetXalign(0)
	hdr.SetVisible(false) // Title already shown in AdwHeaderBar above.
	bar.Append(&hdr.Widget)

	tabAll := gtk.NewButtonWithLabel(state.Tr("library.filterAllMedia", "All"))
	tabMovies := gtk.NewButtonWithLabel(state.Tr("library.tabMovies", "Movies"))
	tabTV := gtk.NewButtonWithLabel(state.Tr("library.tabTV", "TV Shows"))
	tabAudio := gtk.NewButtonWithLabel(state.Tr("library.tabAudio", "Audio"))
	v.tabButtons = []*gtk.Button{tabAll, tabMovies, tabTV, tabAudio}
	tabAll.AddCssClass("suggested-action")
	tabMovies.AddCssClass("flat")
	tabTV.AddCssClass("flat")
	tabAudio.AddCssClass("flat")
	v.onTabAll = func(_ gtk.Button) { v.setTab("all", 0) }
	v.onTabMovies = func(_ gtk.Button) { v.setTab("movie", 1) }
	v.onTabTV = func(_ gtk.Button) { v.setTab("tv", 2) }
	v.onTabAudio = func(_ gtk.Button) { v.setTab("audio", 3) }
	tabAll.ConnectClicked(&v.onTabAll)
	tabMovies.ConnectClicked(&v.onTabMovies)
	tabTV.ConnectClicked(&v.onTabTV)
	tabAudio.ConnectClicked(&v.onTabAudio)
	bar.Append(&tabAll.Widget)
	bar.Append(&tabMovies.Widget)
	bar.Append(&tabTV.Widget)
	bar.Append(&tabAudio.Widget)

	spacer := gtk.NewBox(gtk.OrientationHorizontalValue, 0)
	spacer.SetHexpand(true)
	bar.Append(&spacer.Widget)

	search := gtk.NewSearchEntry()
	search.SetPlaceholderText(state.Tr("library.searchVideos", "Search media…"))
	search.SetWidthChars(10)
	setA11yLabel(search, state.Tr("a11y.searchLibrary", "Search library"))
	v.searchEntry = search
	v.onSearch = func(e gtk.SearchEntry) {
		v.query = strings.ToLower(strings.TrimSpace(e.GetText()))
		v.applyFilter()
	}
	search.ConnectSearchChanged(&v.onSearch)
	bar.Append(&search.Widget)

	fixBtn := gtk.NewButtonWithLabel(state.Tr("library.fixMatch", "Fix Match…"))
	fixBtn.AddCssClass("flat")
	setA11yLabel(fixBtn, state.Tr("library.fixMatch", "Fix Match"))
	v.onFixMatch = func(_ gtk.Button) {
		if len(v.items) == 0 {
			v.mw.ShowToast("No media item available to match")
			return
		}
		v.PromptFixMatch(v.items[0])
	}
	fixBtn.ConnectClicked(&v.onFixMatch)
	bar.Append(&fixBtn.Widget)

	rescan := gtk.NewButtonFromIconName("view-refresh-symbolic")
	rescan.SetTooltipText(state.Tr("library.scanningTitle", "Rescan local library folders"))
	setA11yLabel(rescan, "Rescan local library folders")
	v.onRescan = func(_ gtk.Button) { v.Refresh() }
	rescan.ConnectClicked(&v.onRescan)
	bar.Append(&rescan.Widget)

	addBtn := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Folder…"))
	addBtn.AddCssClass("suggested-action")
	setA11yLabel(addBtn, state.Tr("action.addFolder", "Add Folder"))
	v.onAdd = func(_ gtk.Button) { v.PromptAddFolder() }
	addBtn.ConnectClicked(&v.onAdd)
	bar.Append(&addBtn.Widget)
	barScroll.SetChild(&bar.Widget)
	root.Append(&barScroll.Widget)

	// Configured folders section.
	folderClamp := adw.NewClamp()
	folderClamp.SetMaximumSize(960)
	folderClamp.SetMarginTop(SpaceMD)
	folderClamp.SetMarginStart(SpaceLG)
	folderClamp.SetMarginEnd(SpaceLG)

	folderSection := gtk.NewBox(gtk.OrientationVerticalValue, SpaceXS)
	folderTitle := gtk.NewLabel(state.Tr("library.removeSource", "Configured Folders (click to remove)"))
	folderTitle.AddCssClass("caption")
	folderTitle.AddCssClass("dim-label")
	folderTitle.SetXalign(0)
	folderList := gtk.NewListBox()
	folderList.AddCssClass("boxed-list")
	folderList.SetSelectionMode(gtk.SelectionNoneValue)
	folderList.SetActivateOnSingleClick(true)
	folderList.SetValign(gtk.AlignStartValue)
	v.folderList = folderList
	v.folderSection = folderSection

	v.onFolderClicked = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(v.folders) {
			return
		}
		target := v.folders[idx]
		v.mw.ConfirmDestructive(
			state.Tr("library.removeSource", "Remove Library Folder?"),
			fmt.Sprintf("%s (%s)", state.Tr("library.removeFolderMessage", "Files on disk are not deleted."), target),
			state.Tr("library.removeSource", "Remove"),
			func() {
				if err := v.app.Prefs.RemoveLibraryFolder(target); err != nil {
					v.mw.ShowToast("Failed to remove folder: " + err.Error())
					return
				}
				v.Refresh()
			},
		)
	}
	folderList.ConnectRowActivated(&v.onFolderClicked)
	folderSection.Append(&folderTitle.Widget)
	folderSection.Append(&folderList.Widget)
	folderClamp.SetChild(&folderSection.Widget)
	root.Append(&folderClamp.Widget)

	stack := gtk.NewStack()
	stack.SetVexpand(true)
	v.statusStack = stack

	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	clamp := adw.NewClamp()
	clamp.SetMaximumSize(960)
	clamp.SetMarginTop(SpaceMD)
	clamp.SetMarginBottom(SpaceXL)
	clamp.SetMarginStart(SpaceLG)
	clamp.SetMarginEnd(SpaceLG)

	contentBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	list := gtk.NewListBox()
	list.AddCssClass("boxed-list")
	list.SetSelectionMode(gtk.SelectionNoneValue)
	list.SetActivateOnSingleClick(true)
	list.SetValign(gtk.AlignStartValue)
	setA11yLabel(list, state.Tr("a11y.localMediaItems", "Local media items"))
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
		if idx < 0 || idx >= len(v.items) {
			return
		}
		it := v.items[idx]
		sub := ""
		if len(it.SubtitlePaths) > 0 {
			sub = it.SubtitlePaths[0]
		}
		v.mw.Cinema.SetQueue(v.itemPaths(), idx)
		v.mw.Navigate(models.Route{Kind: "cinema"})
		v.mw.Cinema.OpenMediaWithArtwork(it.Path, it.Title, sub, it.PosterPath, 0)
	}
	list.ConnectRowActivated(&v.onRowActivated)
	contentBox.Append(&list.Widget)

	clamp.SetChild(&contentBox.Widget)
	scroller.SetChild(&clamp.Widget)

	scanningBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	scanningBox.SetValign(gtk.AlignCenterValue)
	scanningBox.SetHalign(gtk.AlignCenterValue)
	if hasAdw(6) {
		sp := adw.NewSpinner()
		scanningBox.Append(&sp.Widget)
	} else {
		sp := gtk.NewSpinner()
		sp.Start()
		scanningBox.Append(&sp.Widget)
	}
	scanTitle := gtk.NewLabel(state.Tr("library.scanningTitle", "Scanning Library…"))
	scanTitle.AddCssClass("title-3")
	scanDesc := gtk.NewLabel(state.Tr("library.scanningSubtitle", "Inspecting configured folders and sidecar NFO metadata in the background."))
	scanDesc.AddCssClass("dim-label")
	scanDesc.SetWrap(true)
	scanDesc.SetJustify(gtk.JustifyCenterValue)
	scanDesc.SetMaxWidthChars(46)
	scanningBox.Append(&scanTitle.Widget)
	scanningBox.Append(&scanDesc.Widget)

	noFolders := adw.NewStatusPage()
	noFolders.SetIconName("folder-videos-symbolic")
	noFolders.SetTitle(state.Tr("library.addSourcePrompt", "No Local Media Folders"))
	noFolders.SetDescription(state.Tr("library.addSourceMessage", "Choose a folder containing videos or audio files."))
	cta := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Library Folder…"))
	cta.AddCssClass("pill")
	cta.AddCssClass("suggested-action")
	cta.SetHalign(gtk.AlignCenterValue)
	cta.ConnectClicked(&v.onAdd)
	noFolders.SetChild(&cta.Widget)

	emptyFolder := adw.NewStatusPage()
	emptyFolder.SetIconName("folder-symbolic")
	emptyFolder.SetTitle(state.Tr("library.emptyFolder", "No Media Files Found"))
	emptyFolder.SetDescription(state.Tr("library.emptyFolderHint", "Configured folders contained no matching media files."))
	efBtnBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	efBtnBox.SetHalign(gtk.AlignCenterValue)
	rescanCTA := gtk.NewButtonWithLabel(state.Tr("action.retry", "Rescan"))
	rescanCTA.AddCssClass("pill")
	rescanCTA.ConnectClicked(&v.onRescan)
	addCTA2 := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Folder…"))
	addCTA2.AddCssClass("pill")
	addCTA2.AddCssClass("suggested-action")
	addCTA2.ConnectClicked(&v.onAdd)
	efBtnBox.Append(&rescanCTA.Widget)
	efBtnBox.Append(&addCTA2.Widget)
	emptyFolder.SetChild(&efBtnBox.Widget)

	stack.AddNamed(&scroller.Widget, "list")
	stack.AddNamed(&scanningBox.Widget, "scanning")
	stack.AddNamed(&noFolders.Widget, "no-folders")
	stack.AddNamed(&emptyFolder.Widget, "empty-folder")
	root.Append(&stack.Widget)

	v.Refresh()
	return v
}

func (v *LocalMediaView) FocusSearch() {
	if v.searchEntry != nil {
		v.searchEntry.GrabFocus()
	}
}

func (v *LocalMediaView) setTab(kind string, activeIdx int) {
	v.tabFilter = kind
	for i, b := range v.tabButtons {
		if i == activeIdx {
			b.RemoveCssClass("flat")
			b.AddCssClass("suggested-action")
		} else {
			b.RemoveCssClass("suggested-action")
			b.AddCssClass("flat")
		}
	}
	v.applyFilter()
}

func (v *LocalMediaView) itemPaths() []string {
	out := make([]string, len(v.items))
	for i, it := range v.items {
		out[i] = it.Path
	}
	return out
}

func (v *LocalMediaView) PromptAddFolder() {
	dlg := gtk.NewFileDialog()
	dlg.SetTitle(state.Tr("settings.addLibraryFolder", "Add Local Media Folder"))
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := dlg.SelectFolderFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil {
			return
		}
		folder := f.GetPath()
		if folder == "" {
			return
		}
		if err := v.app.Prefs.Update(func(p *models.Preferences) {
			if !slices.Contains(p.LibraryFolders, folder) {
				p.LibraryFolders = append(p.LibraryFolders, folder)
			}
		}); err != nil {
			v.mw.ShowToast("Failed to save library folder: " + err.Error())
			return
		}
		v.Refresh()
		v.mw.ShowToast("Added library folder: " + filepath.Base(folder))
	})
	dlg.SelectFolder(&v.mw.Win.Window, nil, cb, token)
}

func (v *LocalMediaView) PromptFixMatch(item models.LocalMediaItem) {
	cp := item
	v.fixTarget = &cp
	if v.fixMatchDlg == nil {
		dlg := adw.NewAlertDialog(state.Tr("library.fixMatchTitle", "Fix Match"), state.Tr("library.fixMatchManualSection", "Manually pin IMDb or Douban metadata in local SQLite cache."))
		box := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
		imdbEnt := gtk.NewEntry()
		imdbEnt.SetPlaceholderText(state.Tr("library.fixMatchIMDbID", "IMDb ID (e.g. tt1375666)"))
		dbEnt := gtk.NewEntry()
		dbEnt.SetPlaceholderText(state.Tr("library.fixMatchDoubanID", "Douban ID (digits)"))
		scEnt := gtk.NewEntry()
		scEnt.SetPlaceholderText(state.Tr("library.fixMatchDoubanScore", "Douban Score (0-10)"))
		box.Append(&imdbEnt.Widget)
		box.Append(&dbEnt.Widget)
		box.Append(&scEnt.Widget)
		dlg.SetExtraChild(&box.Widget)
		dlg.AddResponse("cancel", "Cancel")
		dlg.AddResponse("save", state.Tr("library.fixMatchPin", "Pin Match"))
		dlg.SetResponseAppearance("save", adw.ResponseSuggestedValue)
		dlg.SetDefaultResponse("save")
		dlg.SetCloseResponse("cancel")
		v.fixIMDbEnt = imdbEnt
		v.fixDoubanEnt = dbEnt
		v.fixScoreEnt = scEnt
		v.onFixResp = func(_ adw.AlertDialog, resp string) {
			if resp != "save" || v.fixTarget == nil || v.app.Kernel == nil || v.app.RatingsCacheHandle == "" {
				return
			}
			pin := coreabi.RatingsPin{
				SubjectKey:    "local:" + v.fixTarget.Path,
				LockedAtEpoch: time.Now().Unix(),
			}
			if imdb := strings.TrimSpace(v.fixIMDbEnt.GetText()); imdb != "" {
				pin.IMDbID = &imdb
			}
			if db := strings.TrimSpace(v.fixDoubanEnt.GetText()); db != "" {
				pin.DoubanID = &db
			}
			if scRaw := strings.TrimSpace(v.fixScoreEnt.GetText()); scRaw != "" {
				if f, err := strconv.ParseFloat(scRaw, 64); err == nil && f >= 0 && f <= 10 {
					pin.DoubanScore = &f
				}
			}
			if err := v.app.Kernel.PutRatingsPin(v.app.RatingsCacheHandle, pin); err != nil {
				v.mw.ShowToast("Fix Match save failed: " + err.Error())
				return
			}
			v.mw.ShowToast(state.Tr("library.fixMatchAppliedMatch", "Match saved."))
			v.Refresh()
		}
		dlg.ConnectResponse(&v.onFixResp)
		v.fixMatchDlg = dlg
	}
	v.fixIMDbEnt.SetText(item.IMDbID)
	v.fixDoubanEnt.SetText("")
	v.fixScoreEnt.SetText("")
	v.fixMatchDlg.Present(&v.mw.Win.Widget)
}

func (v *LocalMediaView) rebuildFolderRows(folders []string) {
	for {
		child := v.folderList.GetFirstChild()
		if child == nil {
			break
		}
		v.folderList.Remove(child)
	}
	v.folders = slices.Clone(folders)
	v.folderSection.SetVisible(len(folders) > 0)
	for _, f := range folders {
		row := adw.NewActionRow()
		row.SetActivatable(true)
		row.SetTitle(baseNameOrFull(f))
		row.SetSubtitle(f)
		ic := gtk.NewImageFromIconName("folder-symbolic")
		row.AddPrefix(&ic.Widget)
		rm := gtk.NewImageFromIconName("user-trash-symbolic")
		row.AddSuffix(&rm.Widget)
		v.folderList.Append(&row.Widget)
	}
}

func (v *LocalMediaView) Refresh() {
	snap := v.app.Prefs.Snapshot()
	hidden := v.app.History.HiddenFolderPaths()
	v.rebuildFolderRows(snap.LibraryFolders)

	if len(snap.LibraryFolders) == 0 {
		v.scanGen.Add(1)
		v.allItems = nil
		v.items = nil
		v.statusStack.SetVisibleChildName("no-folders")
		return
	}

	gen := v.scanGen.Add(1)
	v.statusStack.SetVisibleChildName("scanning")
	folders := slices.Clone(snap.LibraryFolders)
	imdbPath := snap.ImdbDatabasePath
	cacheHandle := v.app.RatingsCacheHandle
	kernel := v.app.Kernel

	go func() {
		found := state.ScanLibraryFoldersWithCache(kernel, folders, hidden, imdbPath, cacheHandle)
		v.app.dispatchUI(func() {
			if v.scanGen.Load() != gen {
				return
			}
			v.allItems = found
			v.applyFilter()
		})
	}()
}

func (v *LocalMediaView) applyFilter() {
	for {
		child := v.listBox.GetFirstChild()
		if child == nil {
			break
		}
		v.listBox.Remove(child)
	}
	filtered := make([]models.LocalMediaItem, 0, len(v.allItems))
	for _, it := range v.allItems {
		kind := strings.ToLower(it.Kind)
		if v.tabFilter == "movie" && (kind == "tv" || kind == "episode" || kind == "audio") {
			continue
		}
		if v.tabFilter == "tv" && kind != "tv" && kind != "episode" && it.Season == nil {
			continue
		}
		if v.tabFilter == "audio" && kind != "audio" {
			continue
		}
		if v.query != "" && !strings.Contains(strings.ToLower(it.Title), v.query) && !strings.Contains(strings.ToLower(it.Plot), v.query) {
			continue
		}
		filtered = append(filtered, it)
	}
	// Group TV items cleanly by show title + season + episode.
	sort.SliceStable(filtered, func(i, j int) bool {
		if v.tabFilter == "tv" {
			ti, tj := strings.ToLower(filtered[i].Title), strings.ToLower(filtered[j].Title)
			if ti != tj {
				return ti < tj
			}
			si, sj := 0, 0
			if filtered[i].Season != nil {
				si = *filtered[i].Season
			}
			if filtered[j].Season != nil {
				sj = *filtered[j].Season
			}
			if si != sj {
				return si < sj
			}
			ei, ej := 0, 0
			if filtered[i].Episode != nil {
				ei = *filtered[i].Episode
			}
			if filtered[j].Episode != nil {
				ej = *filtered[j].Episode
			}
			return ei < ej
		}
		return strings.ToLower(filtered[i].Title) < strings.ToLower(filtered[j].Title)
	})

	v.items = filtered
	if len(filtered) == 0 {
		v.statusStack.SetVisibleChildName("empty-folder")
		return
	}
	for _, it := range filtered {
		v.appendMediaRow(it)
	}
	v.statusStack.SetVisibleChildName("list")
}

func (v *LocalMediaView) appendMediaRow(it models.LocalMediaItem) {
	row := adw.NewActionRow()
	row.SetActivatable(true)
	title := it.Title
	if it.Year != nil {
		title = fmt.Sprintf("%s (%d)", it.Title, *it.Year)
	}
	if it.Season != nil && it.Episode != nil {
		title = fmt.Sprintf("%s · S%02dE%02d", title, *it.Season, *it.Episode)
	}
	row.SetTitle(title)

	meta := []string{strings.ToUpper(it.Kind)}
	if it.Season != nil {
		meta = append(meta, fmt.Sprintf(state.Tr("library.seasonNumberFormat", "Season %d"), *it.Season))
	}
	if len(it.SourceTags) > 0 {
		meta = append(meta, strings.Join(it.SourceTags, " · "))
	}
	if len(it.SubtitlePaths) > 0 {
		meta = append(meta, fmt.Sprintf("%d sub", len(it.SubtitlePaths)))
	}
	if it.IMDbRating != nil {
		meta = append(meta, fmt.Sprintf("IMDb %.1f", *it.IMDbRating))
	}
	if it.Plot != "" {
		plot := strings.TrimSpace(it.Plot)
		if len(plot) > 110 {
			plot = plot[:110] + "…"
		}
		meta = append(meta, plot)
	}
	row.SetSubtitle(strings.Join(meta, " · "))

	if it.PosterPath != "" {
		if tex, err := gdk.NewTextureFromFilename(it.PosterPath); err == nil && tex != nil {
			img := gtk.NewImageFromPaintable(tex)
			img.AddCssClass("scena-poster-thumb")
			img.SetPixelSize(52)
			img.SetValign(gtk.AlignCenterValue)
			img.SetHalign(gtk.AlignCenterValue)
			tex.Unref()
			row.AddPrefix(&img.Widget)
		}
	} else {
		icon := gtk.NewImageFromIconName("video-x-generic-symbolic")
		if it.Kind == "audio" {
			icon = gtk.NewImageFromIconName("audio-x-generic-symbolic")
		}
		row.AddPrefix(&icon.Widget)
	}

	playIcon := gtk.NewImageFromIconName("media-playback-start-symbolic")
	row.AddSuffix(&playIcon.Widget)
	v.listBox.Append(&row.Widget)
}
