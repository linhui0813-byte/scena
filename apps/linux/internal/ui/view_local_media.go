package ui

import (
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type LocalMediaView struct {
	Root            *gtk.Box
	app             *AppController
	mw              *MainWindow
	folderList      *gtk.ListBox
	folderSection   *gtk.Box
	listBox         *gtk.ListBox
	statusStack     *gtk.Stack
	folders         []string
	items           []models.LocalMediaItem
	scanGen         atomic.Uint64
	onAdd           func(gtk.Button)
	onRescan        func(gtk.Button)
	onRowActivated  func(gtk.ListBox, uintptr)
	onFolderClicked func(gtk.ListBox, uintptr)
}

func NewLocalMediaView(app *AppController, mw *MainWindow) *LocalMediaView {
	v := &LocalMediaView{app: app, mw: mw}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	bar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	bar.AddCssClass("scena-toolbar-strip")
	hdr := gtk.NewLabel(state.Tr("nav.localMedia", "Local Media"))
	hdr.AddCssClass("heading")
	hdr.SetEllipsize(pango.EllipsizeEndValue)
	hdr.SetHexpand(true)
	hdr.SetXalign(0)
	bar.Append(&hdr.Widget)

	rescan := gtk.NewButtonFromIconName("view-refresh-symbolic")
	rescan.SetTooltipText("Rescan local library folders")
	v.onRescan = func(_ gtk.Button) { v.Refresh() }
	rescan.ConnectClicked(&v.onRescan)
	bar.Append(&rescan.Widget)

	addBtn := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Folder…"))
	addBtn.AddCssClass("suggested-action")
	v.onAdd = func(_ gtk.Button) { v.PromptAddFolder() }
	addBtn.ConnectClicked(&v.onAdd)
	bar.Append(&addBtn.Widget)
	root.Append(&bar.Widget)

	// Configured folders section stays visible above statusStack on BOTH populated and empty-folder states.
	folderClamp := adw.NewClamp()
	folderClamp.SetMaximumSize(920)
	folderClamp.SetMarginTop(SpaceMD)
	folderClamp.SetMarginStart(SpaceLG)
	folderClamp.SetMarginEnd(SpaceLG)

	folderSection := gtk.NewBox(gtk.OrientationVerticalValue, SpaceXS)
	folderTitle := gtk.NewLabel("Configured Folders (click to remove)")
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
			state.Tr("library.removeFolderTitle", "Remove Library Folder?"),
			fmt.Sprintf("Stop scanning %s? Your files on disk will not be deleted.", target),
			state.Tr("library.removeFolderButton", "Remove"),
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

	// Populated list view.
	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	clamp := adw.NewClamp()
	clamp.SetMaximumSize(920)
	clamp.SetMarginTop(SpaceMD)
	clamp.SetMarginBottom(SpaceXL)
	clamp.SetMarginStart(SpaceLG)
	clamp.SetMarginEnd(SpaceLG)

	contentBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)

	mediaTitle := gtk.NewLabel("Media Files")
	mediaTitle.AddCssClass("heading")
	mediaTitle.SetXalign(0)
	contentBox.Append(&mediaTitle.Widget)

	list := gtk.NewListBox()
	list.AddCssClass("boxed-list")
	list.SetSelectionMode(gtk.SelectionNoneValue)
	list.SetActivateOnSingleClick(true)
	list.SetValign(gtk.AlignStartValue)
	v.listBox = list

	// Single reusable RowActivated handler avoids allocating purego callbacks per row.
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
		v.mw.PlayInCinema(it.Path, it.Title, sub, 0)
	}
	list.ConnectRowActivated(&v.onRowActivated)
	contentBox.Append(&list.Widget)

	clamp.SetChild(&contentBox.Widget)
	scroller.SetChild(&clamp.Widget)

	// Honest Scanning page (shown while background goroutine walks folders off GTK main thread).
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

	// Empty state when 0 folders configured.
	noFolders := adw.NewStatusPage()
	noFolders.SetIconName("folder-videos-symbolic")
	noFolders.SetTitle(state.Tr("library.addSourcePrompt", "No Local Media Folders"))
	noFolders.SetDescription(state.Tr("library.addSourceMessage", "Add a folder containing movies, TV episodes, or audio files. Filenames, Kodi/Plex .nfo sidecars, and posters are parsed via Rust core."))
	cta := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Library Folder…"))
	cta.AddCssClass("pill")
	cta.AddCssClass("suggested-action")
	cta.SetHalign(gtk.AlignCenterValue)
	cta.ConnectClicked(&v.onAdd)
	noFolders.SetChild(&cta.Widget)

	// Distinct empty state when folders ARE configured but 0 playable files found.
	emptyFolder := adw.NewStatusPage()
	emptyFolder.SetIconName("folder-symbolic")
	emptyFolder.SetTitle(state.Tr("library.emptyFolder", "No Media Files Found"))
	emptyFolder.SetDescription(state.Tr("library.emptyFolderHint", "Configured folders contained no supported video or audio files (dot-directories and hidden folders are skipped)."))
	efBtnBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	efBtnBox.SetHalign(gtk.AlignCenterValue)
	rescanCTA := gtk.NewButtonWithLabel("Rescan")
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

func (v *LocalMediaView) itemPaths() []string {
	out := make([]string, len(v.items))
	for i, it := range v.items {
		out[i] = it.Path
	}
	return out
}

func (v *LocalMediaView) PromptAddFolder() {
	dlg := gtk.NewFileDialog()
	dlg.SetTitle("Add Local Media Folder")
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
		// Invalidate any in-flight background scan when the last folder is removed!
		v.scanGen.Add(1)
		v.items = nil
		v.statusStack.SetVisibleChildName("no-folders")
		return
	}

	// Scan asynchronously off GTK main thread; generation counter drops stale completions (P1-12).
	gen := v.scanGen.Add(1)
	v.statusStack.SetVisibleChildName("scanning")
	folders := slices.Clone(snap.LibraryFolders)
	imdbPath := snap.ImdbDatabasePath
	kernel := v.app.Kernel

	go func() {
		found := state.ScanLibraryFolders(kernel, folders, hidden, imdbPath)
		v.app.dispatchUI(func() {
			if v.scanGen.Load() != gen {
				return
			}
			v.applyScanResults(found)
		})
	}()
}

func (v *LocalMediaView) applyScanResults(items []models.LocalMediaItem) {
	for {
		child := v.listBox.GetFirstChild()
		if child == nil {
			break
		}
		v.listBox.Remove(child)
	}
	v.items = items
	if len(items) == 0 {
		v.statusStack.SetVisibleChildName("empty-folder")
		return
	}
	for _, it := range items {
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
	row.SetTitle(title)
	meta := []string{strings.ToUpper(it.Kind)}
	if it.Season != nil && it.Episode != nil {
		meta = append(meta, fmt.Sprintf("S%02dE%02d", *it.Season, *it.Episode))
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
	row.SetSubtitle(strings.Join(meta, " · "))

	icon := gtk.NewImageFromIconName("video-x-generic-symbolic")
	if it.Kind == "audio" {
		icon = gtk.NewImageFromIconName("audio-x-generic-symbolic")
	}
	row.AddPrefix(&icon.Widget)

	playIcon := gtk.NewImageFromIconName("media-playback-start-symbolic")
	row.AddSuffix(&playIcon.Widget)

	v.listBox.Append(&row.Widget)
}
