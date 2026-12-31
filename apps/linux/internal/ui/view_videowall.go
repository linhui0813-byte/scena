package ui

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gio"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/extplugin"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

const maxWallSlots = 6

type wallSlot struct {
	card        *gtk.Overlay
	surface     *VideoSurface
	topRev      *gtk.Revealer
	botRev      *gtk.Revealer
	titleLbl    *gtk.Label
	badgeLbl    *gtk.Label
	subLbl      *gtk.Label
	heatmapPic  *gtk.Picture
	audioBtn    *gtk.Button
	preCueBtn   *gtk.Button
	expandBtn   *gtk.Button
	clearBtn    *gtk.Button
	player      *mpv.Player
	hasError    bool
	heatCurve   []float64
	lastHeatKey string
	hovered     bool
	onMotionEn  func(gtk.EventControllerMotion, float64, float64)
	onMotionLv  func(gtk.EventControllerMotion)
	onHeatClick func(gtk.GestureClick, int32, float64, float64)
	onAudio     func(gtk.Button)
	onPreCue    func(gtk.Button)
	onExpand    func(gtk.Button)
	onClear     func(gtk.Button)
}

type trashedTileEntry struct {
	tile  models.TubeWallTile
	index int
}

type VideoWallView struct {
	Root             *gtk.Box
	app              *AppController
	mw               *MainWindow
	stageStack       *gtk.Stack
	grid             *gtk.Grid
	stageRailBox     *gtk.Paned
	heroBox          *gtk.Box
	railBox          *gtk.Box
	slots            [maxWallSlots]*wallSlot
	tiles            []models.TubeWallTile
	trashedTiles     []trashedTileEntry
	layout           string
	heatDirector     bool
	lastDirectorTick time.Time
	lastSwitchAt     time.Time
	activeTileID     string
	preCueTileID     string
	lastActiveTileID string
	wallPaused       bool
	stageActive      bool
	freezeRender     bool

	// 400ms smooth audio crossfade state.
	fadeFromIdx  int
	fadeToIdx    int
	fadeStartAt  time.Time
	fadeActive   bool

	// Real video Hero Window state.
	heroWin        *adw.Window
	heroSurface    *VideoSurface
	heroTitleLbl   *gtk.Label
	heroTileIdx    int
	onHeroClose    func(gtk.Window) bool

	// Dialogs & dock controls.
	layoutDrop   *gtk.DropDown
	heatBtn      *gtk.ToggleButton
	streamDlg    *adw.AlertDialog
	streamEnt    *gtk.Entry
	libDlg       *adw.Dialog
	bmList       *gtk.ListBox
	collList     *gtk.ListBox
	renameDlg    *adw.AlertDialog
	renameEnt    *gtk.Entry
	renameCollIdx int
	timerID      uint32
	lastPanedW   int32

	layoutNotify  notifySlot
	onTick        glib.SourceFunc
	onAdd         func(gtk.Button)
	onStream      func(gtk.Button)
	onFolder      func(gtk.Button)
	onStreamResp  func(adw.AlertDialog, string)
	onRenameResp  func(adw.AlertDialog, string)
	onPreCueNext  func(gtk.Button)
	onPeakJump    func(gtk.Button)
	onRandPeak    func(gtk.Button)
	onBookmark    func(gtk.Button)
	onFavorite    func(gtk.Button)
	onSaveColl    func(gtk.Button)
	onOpenLib     func(gtk.Button)
	onHero        func(gtk.Button)
	onHeatToggle  func(gtk.ToggleButton)
	onMuteAll     func(gtk.Button)
	onHelp        func(gtk.Button)
	onTrim30      func(gio.SimpleAction, uintptr)
	onTrim60      func(gio.SimpleAction, uintptr)
	onUndoTrash   func(gio.SimpleAction, uintptr)
	onBmSeek      func(gio.SimpleAction, uintptr)
	onBmDel       func(gio.SimpleAction, uintptr)
	onCollLoad    func(gio.SimpleAction, uintptr)
	onCollRename  func(gio.SimpleAction, uintptr)
	onCollDel     func(gio.SimpleAction, uintptr)
}

func NewVideoWallView(app *AppController, mw *MainWindow) *VideoWallView {
	snap := app.Prefs.Snapshot()
	lay := snap.WallLayout
	if lay == "" {
		lay = "stageRail"
	}
	v := &VideoWallView{
		app:          app,
		mw:           mw,
		tiles:        snap.VideoWallTiles,
		layout:       lay,
		heatDirector: snap.HeatDirectorEnabled,
		fadeFromIdx:  -1,
		fadeToIdx:    -1,
		heroTileIdx:  -1,
	}
	if len(v.tiles) > maxWallSlots {
		v.tiles = v.tiles[:maxWallSlots]
	}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	root.AddCssClass("scena-wall-root")
	v.Root = root

	// Full-bleed dark #0A0B0E canvas with floating bottom dark glass dock (ZERO light top strip!).
	wallOverlay := gtk.NewOverlay()
	wallOverlay.AddCssClass("scena-wall-root")
	wallOverlay.SetVexpand(true)
	wallOverlay.SetHexpand(true)

	stageStack := gtk.NewStack()
	stageStack.SetVexpand(true)
	stageStack.SetHexpand(true)
	v.stageStack = stageStack

	// Broadcast empty state (replaces ugly "Empty Slot 1/2/3/4" grid boxes!).
	emptyBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	emptyBox.AddCssClass("scena-wall-root")
	emptyBox.SetValign(gtk.AlignCenterValue)
	emptyBox.SetHalign(gtk.AlignCenterValue)
	eIcon := gtk.NewImageFromIconName("view-grid-symbolic")
	eIcon.AddCssClass("scena-cinema-title")
	eIcon.SetPixelSize(52)
	eTitle := gtk.NewLabel(state.Tr("wall.emptyTitle", "Broadcast Video Wall"))
	eTitle.AddCssClass("title-2")
	eTitle.AddCssClass("scena-cinema-title")
	eDesc := gtk.NewLabel(state.Tr("wall.emptyDescription", "Load up to 6 simultaneous streams or videos into a 74% Hero Stage + 26% Vertical Rail with heatmap director and 400ms audio crossfade."))
	eDesc.AddCssClass("scena-cinema-dim")
	eDesc.SetWrap(true)
	eDesc.SetJustify(gtk.JustifyCenterValue)
	eDesc.SetMaxWidthChars(54)
	ctaRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	ctaRow.SetHalign(gtk.AlignCenterValue)
	ctaAdd := gtk.NewButtonWithLabel(state.Tr("wall.addVideoAction", "Add Video…"))
	ctaAdd.AddCssClass("pill")
	ctaAdd.AddCssClass("suggested-action")
	ctaURL := gtk.NewButtonWithLabel(state.Tr("wall.addStreamURLAction", "Add Stream URL…"))
	ctaURL.AddCssClass("pill")
	ctaDir := gtk.NewButtonWithLabel(state.Tr("wall.loadFolderAction", "Load Folder…"))
	ctaDir.AddCssClass("pill")
	ctaLib := gtk.NewButtonWithLabel(state.Tr("wall.collectionsAction", "Collections…"))
	ctaLib.AddCssClass("pill")
	v.onAdd = func(_ gtk.Button) { v.PromptAddTile() }
	v.onStream = func(_ gtk.Button) { v.promptAddStreamURL() }
	v.onFolder = func(_ gtk.Button) { v.promptLoadFolder() }
	v.onOpenLib = func(_ gtk.Button) { v.showWallLibraryDialog() }
	ctaAdd.ConnectClicked(&v.onAdd)
	ctaURL.ConnectClicked(&v.onStream)
	ctaDir.ConnectClicked(&v.onFolder)
	ctaLib.ConnectClicked(&v.onOpenLib)
	ctaRow.Append(&ctaAdd.Widget)
	ctaRow.Append(&ctaURL.Widget)
	ctaRow.Append(&ctaDir.Widget)
	ctaRow.Append(&ctaLib.Widget)
	emptyBox.Append(&eIcon.Widget)
	emptyBox.Append(&eTitle.Widget)
	emptyBox.Append(&eDesc.Widget)
	emptyBox.Append(&ctaRow.Widget)

	// Container 1: Grid (1x2, 2x2, 2x3).
	grid := gtk.NewGrid()
	grid.SetColumnSpacing(SpaceSM)
	grid.SetRowSpacing(SpaceSM)
	grid.SetColumnHomogeneous(true)
	grid.SetRowHomogeneous(true)
	grid.SetMarginTop(SpaceSM)
	grid.SetMarginBottom(80)
	grid.SetMarginStart(SpaceSM)
	grid.SetMarginEnd(SpaceSM)
	v.grid = grid

	// Container 2: True 74% Hero Stage + 26% Vertical Rail.
	paned := gtk.NewPaned(gtk.OrientationHorizontalValue)
	paned.SetWideHandle(false)
	paned.SetResizeStartChild(true)
	paned.SetResizeEndChild(false)
	paned.SetMarginTop(SpaceSM)
	paned.SetMarginBottom(80)
	paned.SetMarginStart(SpaceSM)
	paned.SetMarginEnd(SpaceSM)
	heroBox := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	heroBox.SetHexpand(true)
	heroBox.SetVexpand(true)
	heroBox.SetMarginEnd(SpaceXS)
	railBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	railBox.SetVexpand(true)
	railBox.SetSizeRequest(210, -1)
	railBox.SetMarginStart(SpaceXS)
	paned.SetStartChild(&heroBox.Widget)
	paned.SetEndChild(&railBox.Widget)
	v.stageRailBox = paned
	v.heroBox = heroBox
	v.railBox = railBox

	v.setupFixedSlots()
	stageStack.AddNamed(&emptyBox.Widget, "empty")
	stageStack.AddNamed(&grid.Widget, "grid")
	stageStack.AddNamed(&paned.Widget, "stageRail")
	wallOverlay.SetChild(&stageStack.Widget)

	// Floating bottom dark glass dock (full width scroll wrapper so centered dock never collapses!).
	dockScroll := gtk.NewScrolledWindow()
	dockScroll.SetPolicy(gtk.PolicyAutomaticValue, gtk.PolicyNeverValue)
	dockScroll.SetPropagateNaturalWidth(true)
	dockScroll.SetPropagateNaturalHeight(true)
	dockScroll.SetValign(gtk.AlignEndValue)
	dockScroll.SetHalign(gtk.AlignCenterValue)
	dockScroll.SetMarginBottom(SpaceMD)
	dockScroll.SetMarginStart(SpaceMD)
	dockScroll.SetMarginEnd(SpaceMD)

	dock := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	dock.AddCssClass("scena-hud-glass")

	layoutDrop := gtk.NewDropDown(gtk.NewStringList([]string{
		"1×2",
		"2×2",
		"2×3",
		state.Tr("wall.layout.stageRail", "Stage+Rail"),
		state.Tr("wall.layout.spotlight", "Spotlight"),
	}), nil)
	for i, l := range wallLayoutIDs {
		if l == lay {
			layoutDrop.SetSelected(uint32(i))
			break
		}
	}
	v.layoutDrop = layoutDrop
	v.layoutNotify.watchUint(&layoutDrop.Object, layoutDrop.GetSelected, func(sel uint32) {
		if int(sel) < len(wallLayoutIDs) {
			v.SetLayout(wallLayoutIDs[sel])
		}
	})
	dock.Append(&layoutDrop.Widget)

	heatBtn := gtk.NewToggleButton()
	heatBtn.SetLabel(state.Tr("tubeWall.director", "Director"))
	heatBtn.SetTooltipText(state.Tr("wall.heatDirectorTooltip", "Heat Director (auto-focus peak moments)"))
	heatBtn.SetActive(v.heatDirector)
	v.heatBtn = heatBtn
	v.onHeatToggle = func(b gtk.ToggleButton) { v.SetHeatDirector(b.GetActive()) }
	heatBtn.ConnectToggled(&v.onHeatToggle)
	dock.Append(&heatBtn.Widget)

	nextBtn := gtk.NewButtonFromIconName("media-skip-forward-symbolic")
	nextBtn.AddCssClass("flat")
	nextBtn.SetTooltipText(state.Tr("wall.nextTileTooltip", "Send Next Tile to Stage (N)"))
	v.onPreCueNext = func(_ gtk.Button) { v.PromoteNextToStage() }
	nextBtn.ConnectClicked(&v.onPreCueNext)
	dock.Append(&nextBtn.Widget)

	peakBtn := gtk.NewButtonFromIconName("starred-symbolic")
	peakBtn.AddCssClass("flat")
	peakBtn.SetTooltipText(state.Tr("wall.startAtFirstPeak", "Start at First Peak"))
	v.onPeakJump = func(_ gtk.Button) { v.JumpActiveToPeak(false) }
	peakBtn.ConnectClicked(&v.onPeakJump)
	dock.Append(&peakBtn.Widget)

	randBtn := gtk.NewButtonFromIconName("media-playlist-shuffle-symbolic")
	randBtn.AddCssClass("flat")
	randBtn.SetTooltipText(state.Tr("wall.randomHeatPoint", "Random Heat Point"))
	v.onRandPeak = func(_ gtk.Button) { v.JumpActiveToPeak(true) }
	randBtn.ConnectClicked(&v.onRandPeak)
	dock.Append(&randBtn.Widget)

	bmBtn := gtk.NewButtonFromIconName("bookmark-new-symbolic")
	bmBtn.AddCssClass("flat")
	bmBtn.SetTooltipText(state.Tr("wall.bookmarkActiveTooltip", "Bookmark Active Tile (B)"))
	v.onBookmark = func(_ gtk.Button) { v.BookmarkActiveTile() }
	bmBtn.ConnectClicked(&v.onBookmark)
	dock.Append(&bmBtn.Widget)

	favBtn := gtk.NewButtonFromIconName("non-starred-symbolic")
	favBtn.AddCssClass("flat")
	favBtn.SetTooltipText(state.Tr("wall.sourceFavorites", "Toggle Favorite"))
	setA11yLabel(favBtn, state.Tr("wall.sourceFavorites", "Toggle Favorite"))
	v.onFavorite = func(_ gtk.Button) { v.ToggleActiveFavorite() }
	favBtn.ConnectClicked(&v.onFavorite)
	dock.Append(&favBtn.Widget)

	trimMenu := gio.NewMenu()
	trimMenu.Append(state.Tr("wall.trimClip", "Trim Clip")+" (±30s)", "wall.trim-30")
	trimMenu.Append(state.Tr("wall.trimClip", "Trim Clip")+" (±60s)", "wall.trim-60")
	trimBtn := gtk.NewMenuButton()
	trimBtn.SetIconName("edit-cut-symbolic")
	trimBtn.AddCssClass("flat")
	trimBtn.SetTooltipText(state.Tr("wall.trimClip", "Trim Clip"))
	setA11yLabel(trimBtn, state.Tr("wall.trimClip", "Trim Clip"))
	trimBtn.SetMenuModel(&trimMenu.MenuModel)
	dock.Append(&trimBtn.Widget)
	v.setupWallDockActions(&root.Widget)

	saveBtn := gtk.NewButtonFromIconName("document-save-symbolic")
	saveBtn.AddCssClass("flat")
	saveBtn.SetTooltipText(state.Tr("wall.saveCollection", "Save Collection"))
	v.onSaveColl = func(_ gtk.Button) { v.SaveCollection() }
	saveBtn.ConnectClicked(&v.onSaveColl)
	dock.Append(&saveBtn.Widget)

	libBtn := gtk.NewButtonFromIconName("folder-saved-search-symbolic")
	libBtn.AddCssClass("flat")
	libBtn.SetTooltipText(state.Tr("wall.bookmarksAndCollections", "Bookmarks & Collections"))
	libBtn.ConnectClicked(&v.onOpenLib)
	dock.Append(&libBtn.Widget)

	addBtn := gtk.NewButtonFromIconName("list-add-symbolic")
	addBtn.AddCssClass("suggested-action")
	addBtn.SetTooltipText(state.Tr("wall.tile.addLocal", "Add Local Video Tile"))
	addBtn.ConnectClicked(&v.onAdd)
	dock.Append(&addBtn.Widget)

	urlBtn := gtk.NewButtonFromIconName("network-workgroup-symbolic")
	urlBtn.AddCssClass("flat")
	urlBtn.SetTooltipText(state.Tr("wall.addStreamURLTitle", "Add Stream URL"))
	urlBtn.ConnectClicked(&v.onStream)
	dock.Append(&urlBtn.Widget)

	dirBtn := gtk.NewButtonFromIconName("folder-open-symbolic")
	dirBtn.AddCssClass("flat")
	dirBtn.SetTooltipText(state.Tr("wall.loadFolderTooltip", "Load Folder into Wall"))
	dirBtn.ConnectClicked(&v.onFolder)
	dock.Append(&dirBtn.Widget)

	muteBtn := gtk.NewButtonFromIconName("audio-volume-muted-symbolic")
	muteBtn.AddCssClass("flat")
	muteBtn.SetTooltipText(state.Tr("wall.muteAllTooltip", "Mute All (M)"))
	v.onMuteAll = func(_ gtk.Button) { v.MuteAll() }
	muteBtn.ConnectClicked(&v.onMuteAll)
	dock.Append(&muteBtn.Widget)

	heroBtn := gtk.NewButtonFromIconName("video-display-symbolic")
	heroBtn.AddCssClass("flat")
	heroBtn.SetTooltipText(state.Tr("wall.openHeroWindowTooltip", "Open Live Hero Display Window"))
	v.onHero = func(_ gtk.Button) { v.OpenHeroWindow() }
	heroBtn.ConnectClicked(&v.onHero)
	dock.Append(&heroBtn.Widget)

	helpBtn := gtk.NewButtonFromIconName("help-about-symbolic")
	helpBtn.AddCssClass("flat")
	helpBtn.SetTooltipText(state.Tr("shortcuts.title", "Keyboard Shortcuts") + " (?)")
	v.onHelp = func(_ gtk.Button) { v.mw.ShowShortcutsDialog() }
	helpBtn.ConnectClicked(&v.onHelp)
	dock.Append(&helpBtn.Widget)

	dockScroll.SetChild(&dock.Widget)
	wallOverlay.AddOverlay(&dockScroll.Widget)
	root.Append(&wallOverlay.Widget)

	v.Refresh()

	v.onTick = func(_ uintptr) bool {
		if v.stageActive && !v.freezeRender {
			v.updateCrossfade()
			v.renderAllSlots()
			v.runHeatDirector()
			v.syncStageRailRatio()
		}
		return true
	}
	v.timerID = glib.TimeoutAdd(33, &v.onTick, 0)
	return v
}

func (v *VideoWallView) syncStageRailRatio() {
	if v.layout != "stageRail" || v.stageRailBox == nil {
		return
	}
	w := v.stageRailBox.GetWidth()
	if w > 300 && w != v.lastPanedW {
		v.lastPanedW = w
		hero, _ := ComputeStageRailGeometry(float64(w), float64(v.stageRailBox.GetHeight()), max(2, len(v.tiles)))
		v.stageRailBox.SetPosition(int32(hero.W))
	}
}

func (v *VideoWallView) ActiveTileTitle() string {
	for _, t := range v.tiles {
		if t.ID == v.activeTileID {
			return t.Title
		}
	}
	return ""
}

func (v *VideoWallView) setupFixedSlots() {
	for i := 0; i < maxWallSlots; i++ {
		v.slots[i] = v.createFixedSlot(i)
	}
}

func (v *VideoWallView) SetLayout(layout string) {
	v.layout = layout
	v.lastPanedW = 0
	_ = v.app.Prefs.Update(func(p *models.Preferences) { p.WallLayout = layout })
	v.applyLayout(layout)
}

func (v *VideoWallView) applyLayout(layout string) {
	for i := 0; i < maxWallSlots; i++ {
		if parent := v.slots[i].card.GetParent(); parent != nil {
			if parent.GoPointer() == v.grid.GoPointer() {
				v.grid.Remove(&v.slots[i].card.Widget)
			} else if parent.GoPointer() == v.heroBox.GoPointer() {
				v.heroBox.Remove(&v.slots[i].card.Widget)
			} else if parent.GoPointer() == v.railBox.GoPointer() {
				v.railBox.Remove(&v.slots[i].card.Widget)
			}
		}
		v.slots[i].card.SetVisible(false)
	}
	if len(v.tiles) == 0 {
		v.stageStack.SetVisibleChildName("empty")
		return
	}
	n := len(v.tiles)
	if n > maxWallSlots {
		n = maxWallSlots
	}
	switch layout {
	case "spotlight":
		heroIdx := 0
		for i := 0; i < n; i++ {
			if v.tiles[i].ID == v.activeTileID {
				heroIdx = i
				break
			}
		}
		v.grid.Attach(&v.slots[heroIdx].card.Widget, 0, 0, 1, 1)
		v.slots[heroIdx].card.SetVisible(true)
		v.stageStack.SetVisibleChildName("grid")
	case "stageRail":
		heroIdx := 0
		for i := 0; i < n; i++ {
			if v.tiles[i].ID == v.activeTileID {
				heroIdx = i
				break
			}
		}
		v.slots[heroIdx].card.SetVexpand(true)
		v.slots[heroIdx].card.SetHexpand(true)
		v.heroBox.Append(&v.slots[heroIdx].card.Widget)
		v.slots[heroIdx].card.SetVisible(true)
		for i := 0; i < n; i++ {
			if i == heroIdx {
				continue
			}
			v.slots[i].card.SetVexpand(true)
			v.slots[i].card.SetHexpand(true)
			v.railBox.Append(&v.slots[i].card.Widget)
			v.slots[i].card.SetVisible(true)
		}
		v.stageStack.SetVisibleChildName("stageRail")
		v.syncStageRailRatio()
	case "1x2":
		for i := 0; i < min(2, n); i++ {
			v.grid.Attach(&v.slots[i].card.Widget, int32(i), 0, 1, 1)
			v.slots[i].card.SetVisible(true)
		}
		v.stageStack.SetVisibleChildName("grid")
	case "2x3":
		for i := 0; i < min(6, n); i++ {
			v.grid.Attach(&v.slots[i].card.Widget, int32(i%3), int32(i/3), 1, 1)
			v.slots[i].card.SetVisible(true)
		}
		v.stageStack.SetVisibleChildName("grid")
	default: // "2x2"
		for i := 0; i < min(4, n); i++ {
			v.grid.Attach(&v.slots[i].card.Widget, int32(i%2), int32(i/2), 1, 1)
			v.slots[i].card.SetVisible(true)
		}
		v.stageStack.SetVisibleChildName("grid")
	}
}

func (v *VideoWallView) SetHeatDirector(on bool) {
	v.heatDirector = on
	if v.heatBtn != nil && v.heatBtn.GetActive() != on {
		v.heatBtn.SetActive(on)
	}
	_ = v.app.Prefs.Update(func(p *models.Preferences) { p.HeatDirectorEnabled = on })
}

func nextStageTileID(tiles []models.TubeWallTile, activeID, preCueID string) string {
	if len(tiles) < 2 {
		return ""
	}
	if preCueID != "" && preCueID != activeID {
		for _, t := range tiles {
			if t.ID == preCueID {
				return t.ID
			}
		}
	}
	cur := 0
	for i, t := range tiles {
		if t.ID == activeID {
			cur = i
			break
		}
	}
	return tiles[(cur+1)%len(tiles)].ID
}

func (v *VideoWallView) PromoteNextToStage() {
	nextID := nextStageTileID(v.tiles, v.activeTileID, v.preCueTileID)
	if nextID == "" {
		return
	}
	v.SelectAudioTile(nextID)
}

func (v *VideoWallView) JumpActiveToPeak(random bool) {
	if len(v.tiles) == 0 {
		return
	}
	idx := 0
	for i, t := range v.tiles {
		if t.ID == v.activeTileID {
			idx = i
			break
		}
	}
	s := v.slots[idx]
	if s.player == nil {
		return
	}
	dur := s.player.Snapshot().Duration
	if dur <= 0 {
		return
	}
	var frac float64
	if random {
		frac = PickRandomHeatPoint(s.heatCurve, time.Now().UnixNano())
	} else {
		frac = FindFirstHeatPeak(s.heatCurve, 0.72)
	}
	if frac <= 0 {
		frac = 0.25
	}
	s.player.SeekAbsolute(frac * dur)
	v.mw.ShowToast(fmt.Sprintf(state.Tr("wall.jumpedToFormat", "Jumped to %s"), formatClock(frac*dur)))
}

func (v *VideoWallView) runHeatDirector() {
	if !v.heatDirector || len(v.tiles) < 2 || time.Since(v.lastDirectorTick) < 2*time.Second {
		return
	}
	snapPrefs := v.app.Prefs.Snapshot()
	minHold := snapPrefs.WallMinHoldSec
	cooldown := snapPrefs.WallCooldownSec
	if minHold <= 0 {
		minHold, _, cooldown = state.WallPacingDefaults(snapPrefs.WallDirectorPacingPreset)
	}
	waitSec := minHold
	if cooldown > waitSec {
		waitSec = cooldown
	}
	if !v.lastSwitchAt.IsZero() && time.Since(v.lastSwitchAt) < time.Duration(waitSec*float64(time.Second)) {
		return
	}
	v.lastDirectorTick = time.Now()
	bestIdx := -1
	bestHeat := 0.0
	for i := 0; i < len(v.tiles) && i < maxWallSlots; i++ {
		s := v.slots[i]
		if s.player == nil || len(s.heatCurve) == 0 {
			continue
		}
		snap := s.player.Snapshot()
		if snap.Duration <= 0 {
			continue
		}
		pos := int((snap.Position / snap.Duration) * float64(len(s.heatCurve)-1))
		if pos < 0 {
			pos = 0
		} else if pos >= len(s.heatCurve) {
			pos = len(s.heatCurve) - 1
		}
		if s.heatCurve[pos] > bestHeat {
			bestHeat = s.heatCurve[pos]
			bestIdx = i
		}
	}
	if bestIdx >= 0 && v.tiles[bestIdx].ID != v.activeTileID {
		if v.app.Prefs.WallPreCueEnabled() {
			v.preCueTileID = v.tiles[bestIdx].ID
		}
		v.SelectAudioTile(v.tiles[bestIdx].ID)
	}
}

func (v *VideoWallView) loadHeatCurveAsync(idx int, source string) {
	if !v.app.Prefs.IsPluginEnabled("com.scenaplayer.plugin.ytdlp") {
		return
	}
	exe := extplugin.LocateYtDlpExecutable()
	if exe == "" || strings.HasPrefix(strings.ToLower(source), "http") || strings.HasPrefix(strings.ToLower(source), "web:") {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		res, err := extplugin.InspectSidecar(ctx, exe, source, 0)
		if err != nil || res == nil || res.Overlay == nil || len(res.Overlay.Curve) == 0 {
			return
		}
		curve := res.Overlay.Curve
		v.app.dispatchUI(func() {
			if idx >= 0 && idx < maxWallSlots && v.slots[idx] != nil {
				v.slots[idx].heatCurve = curve
				v.slots[idx].lastHeatKey = ""
			}
		})
	}()
}

func (v *VideoWallView) BookmarkActiveTile() {
	if len(v.tiles) == 0 {
		v.mw.ShowToast(state.Tr("wall.noTilesToBookmark", "No Video Wall tiles to bookmark"))
		return
	}
	idx := 0
	for i, t := range v.tiles {
		if t.ID == v.activeTileID {
			idx = i
			break
		}
	}
	pos := 0.0
	if idx < maxWallSlots && v.slots[idx].player != nil {
		pos = v.slots[idx].player.Snapshot().Position
	}
	bm := models.WallBookmark{
		ID:       fmt.Sprintf("bm-%d", time.Now().UnixNano()),
		TileID:   v.tiles[idx].ID,
		Source:   v.tiles[idx].Source,
		Title:    v.tiles[idx].Title,
		Position: pos,
	}
	_ = v.app.Prefs.Update(func(p *models.Preferences) {
		p.WallBookmarks = append(p.WallBookmarks, bm)
	})
	v.slots[idx].lastHeatKey = ""
	v.mw.ShowToast(fmt.Sprintf(state.Tr("wall.bookmarkedFormat", "Bookmarked %s @ %s"), bm.Title, formatClock(bm.Position)))
}

func (v *VideoWallView) SaveCollection() {
	if len(v.tiles) == 0 {
		v.mw.ShowToast(state.Tr("wall.noTilesForCollection", "No tiles to save in collection"))
		return
	}
	srcs := make([]string, len(v.tiles))
	for i, t := range v.tiles {
		srcs[i] = t.Source
	}
	coll := models.WallCollection{
		ID:      fmt.Sprintf("coll-%d", time.Now().UnixNano()),
		Name:    fmt.Sprintf(state.Tr("wall.defaultCollectionNameFormat", "Wall %s"), time.Now().Format("15:04")),
		Sources: srcs,
	}
	_ = v.app.Prefs.Update(func(p *models.Preferences) {
		p.WallCollections = append(p.WallCollections, coll)
	})
	v.mw.ShowToast(fmt.Sprintf(state.Tr("wall.savedCollectionFormat", "Saved collection %q (%d tiles)"), coll.Name, len(srcs)))
}

// OpenHeroWindow transfers the active tile's live *mpv.Player to a real VideoSurface
// (strictly respecting libmpv's single render-context invariant) and returns it cleanly on close.
func isUnsupportedWebTile(source string) bool {
	low := strings.ToLower(strings.TrimSpace(source))
	return strings.HasPrefix(low, "web:") || strings.HasPrefix(low, "webchannel:")
}

func (v *VideoWallView) SetStageActive(active bool) {
	v.stageActive = active
	for i := 0; i < maxWallSlots; i++ {
		p := v.slots[i].player
		if p == nil {
			continue
		}
		if !active || v.wallPaused {
			p.SetMute(true)
			p.SetPaused(true)
		} else {
			p.SetPaused(false)
			isAudioOn := i < len(v.tiles) && v.tiles[i].IsAudioOn
			p.SetMute(!isAudioOn)
		}
	}
	v.syncSNIPlayback()
}

func (v *VideoWallView) SetPaused(paused bool) {
	v.wallPaused = paused
	if paused && v.activeTileID != "" {
		v.lastActiveTileID = v.activeTileID
	}
	if !paused && v.activeTileID == "" && v.lastActiveTileID != "" {
		v.activeTileID = v.lastActiveTileID
	}
	activeTitle := ""
	for i := 0; i < maxWallSlots; i++ {
		p := v.slots[i].player
		if p == nil {
			continue
		}
		p.SetPaused(paused || !v.stageActive)
		isAudioOn := i < len(v.tiles) && v.tiles[i].ID == v.activeTileID && !paused && v.stageActive
		v.tiles[i].IsAudioOn = isAudioOn
		if isAudioOn {
			activeTitle = v.tiles[i].Title
		}
		p.SetMute(!isAudioOn)
	}
	v.updateSlotChrome()
	if paused {
		v.app.MPRIS.UpdateState("Paused", activeTitle, "Scena Video Wall", 0, 0, 1.0)
	} else {
		v.app.MPRIS.UpdateState("Playing", activeTitle, "Scena Video Wall", 0, 0, 1.0)
	}
	v.syncSNIPlayback()
	if v.mw != nil {
		v.mw.RebuildSidebar()
	}
}

func (v *VideoWallView) TogglePlayPause() {
	if len(v.tiles) == 0 {
		return
	}
	if !v.wallPaused {
		v.SetPaused(true)
		return
	}
	if v.activeTileID == "" && v.lastActiveTileID == "" {
		v.lastActiveTileID = v.tiles[0].ID
	}
	v.SetPaused(false)
}

func (v *VideoWallView) Stop() {
	v.SetPaused(true)
	v.app.MPRIS.UpdateState("Stopped", "", "", 0, 0, 1.0)
	v.app.SyncSNIPlayback()
}

func (v *VideoWallView) PromptAddTile() {
	if len(v.tiles) >= maxWallSlots {
		v.mw.ShowToast(state.Tr("wall.maxTilesError", "Video Wall supports up to 6 active tiles."))
		return
	}
	dlg := gtk.NewFileDialog()
	dlg.SetTitle(state.Tr("wall.tile.addLocal", "Add Local Video Tile"))
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := dlg.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil {
			return
		}
		if path := f.GetPath(); path != "" {
			v.AddTile(path, filepath.Base(path))
		}
	})
	dlg.Open(&v.mw.Win.Window, nil, cb, token)
}

func (v *VideoWallView) AddTile(source, title string) {
	if len(v.tiles) >= maxWallSlots {
		return
	}
	tile := models.TubeWallTile{
		ID:         fmt.Sprintf("tile-%d", time.Now().UnixNano()),
		Title:      title,
		Source:     source,
		Subtitle:   state.Tr("nav.muteSource", "Muted"),
		Resolution: "Auto",
	}
	next := append(append([]models.TubeWallTile(nil), v.tiles...), tile)
	if err := v.app.Prefs.Update(func(p *models.Preferences) { p.VideoWallTiles = next }); err != nil {
		v.mw.ShowToast(state.Tr("wall.saveTileFailedPrefix", "Failed to save Video Wall tile: ") + err.Error())
		return
	}
	v.tiles = next
	if v.activeTileID == "" {
		v.activeTileID = tile.ID
	}
	v.Refresh()
}

func (v *VideoWallView) RemoveTile(idx int) {
	if idx < 0 || idx >= len(v.tiles) {
		return
	}
	removed := v.tiles[idx]
	v.restoreHeroPlayerToWall()
	next := append([]models.TubeWallTile(nil), v.tiles[:idx]...)
	next = append(next, v.tiles[idx+1:]...)
	if err := v.app.Prefs.Update(func(p *models.Preferences) { p.VideoWallTiles = next }); err != nil {
		v.mw.ShowToast(state.Tr("wall.removeTileFailedPrefix", "Failed to remove tile: ") + err.Error())
		return
	}
	v.trashedTiles = append(v.trashedTiles, trashedTileEntry{tile: removed, index: idx})
	if len(v.trashedTiles) > 10 {
		v.trashedTiles = v.trashedTiles[len(v.trashedTiles)-10:]
	}
	for i := 0; i < maxWallSlots; i++ {
		if v.slots[i].player != nil {
			if v.slots[i].surface != nil {
				v.slots[i].surface.SetPlayer(nil)
			}
			v.slots[i].player.Close()
			v.slots[i].player = nil
		}
	}
	v.fadeActive = false
	v.fadeFromIdx = -1
	v.fadeToIdx = -1
	v.tiles = next
	v.Refresh()
	t := adw.NewToast(removed.Title)
	t.SetTimeout(6)
	t.SetButtonLabel(state.Tr("wall.undoTrash", "Undo Trash"))
	t.SetActionName("wall.undo-trash")
	v.mw.ToastOverlay.AddToast(t)
}

func (v *VideoWallView) UndoTrash() bool {
	if len(v.trashedTiles) == 0 || len(v.tiles) >= maxWallSlots {
		return false
	}
	last := v.trashedTiles[len(v.trashedTiles)-1]
	v.trashedTiles = v.trashedTiles[:len(v.trashedTiles)-1]
	idx := last.index
	if idx < 0 {
		idx = 0
	}
	if idx > len(v.tiles) {
		idx = len(v.tiles)
	}
	next := make([]models.TubeWallTile, 0, len(v.tiles)+1)
	next = append(next, v.tiles[:idx]...)
	next = append(next, last.tile)
	next = append(next, v.tiles[idx:]...)
	if err := v.app.Prefs.Update(func(p *models.Preferences) { p.VideoWallTiles = next }); err != nil {
		v.mw.ShowToast(err.Error())
		return false
	}
	v.tiles = next
	v.activeTileID = last.tile.ID
	v.Refresh()
	v.mw.ShowToast(state.Tr("wall.undoTrash", "Undo Trash") + ": " + last.tile.Title)
	return true
}

func (v *VideoWallView) setupWallDockActions(target *gtk.Widget) {
	grp := gio.NewSimpleActionGroup()
	a30 := gio.NewSimpleAction("trim-30", nil)
	v.onTrim30 = func(_ gio.SimpleAction, _ uintptr) { v.TrimActiveClip(30) }
	a30.ConnectActivate(&v.onTrim30)
	grp.AddAction(a30)

	a60 := gio.NewSimpleAction("trim-60", nil)
	v.onTrim60 = func(_ gio.SimpleAction, _ uintptr) { v.TrimActiveClip(60) }
	a60.ConnectActivate(&v.onTrim60)
	grp.AddAction(a60)

	aUndo := gio.NewSimpleAction("undo-trash", nil)
	v.onUndoTrash = func(_ gio.SimpleAction, _ uintptr) { v.UndoTrash() }
	aUndo.ConnectActivate(&v.onUndoTrash)
	grp.AddAction(aUndo)
	target.InsertActionGroup("wall", grp)
}

func (v *VideoWallView) ToggleActiveFavorite() {
	if v.app.Favorites == nil || len(v.tiles) == 0 {
		return
	}
	idx := 0
	for i, t := range v.tiles {
		if t.ID == v.activeTileID {
			idx = i
			break
		}
	}
	src := v.tiles[idx].Source
	on := !v.app.Favorites.IsFavorite(src)
	if err := v.app.Favorites.SetFavorite(src, on); err != nil {
		v.mw.ShowToast(err.Error())
		return
	}
	if on {
		v.mw.ShowToast(state.Tr("wall.sourceFavorites", "Favorites") + ": " + v.tiles[idx].Title)
	} else {
		v.mw.ShowToast(state.Tr("wall.tile.removeFavorite", "Remove Favorite") + ": " + v.tiles[idx].Title)
	}
}

func (v *VideoWallView) TrimActiveClip(halfWindowSec float64) {
	if len(v.tiles) == 0 {
		v.mw.ShowToast(state.Tr("wall.noTilesToBookmark", "No active Video Wall tile"))
		return
	}
	ffmpegBin := LocateFFmpegExecutable()
	if ffmpegBin == "" {
		v.mw.ShowToast(state.Tr("wall.trimFFmpegMissing", "ffmpeg is not installed — cannot trim clip"))
		return
	}
	idx := 0
	for i, t := range v.tiles {
		if t.ID == v.activeTileID {
			idx = i
			break
		}
	}
	tile := v.tiles[idx]
	if isUnsupportedWebTile(tile.Source) {
		v.mw.ShowToast(state.Tr("wall.webTileNotice", "Web tiles cannot be trimmed directly."))
		return
	}
	pos := 0.0
	if idx < maxWallSlots && v.slots[idx].player != nil {
		pos = v.slots[idx].player.Snapshot().Position
	}
	startSec := pos - halfWindowSec
	if startSec < 0 {
		startSec = 0
	}
	durSec := halfWindowSec * 2
	favDir := v.app.Prefs.ResolvedWallFavoritesDir()
	_ = os.MkdirAll(favDir, 0o700)
	ext := filepath.Ext(tile.Source)
	if ext == "" || len(ext) > 6 {
		ext = ".mp4"
	}
	base := strings.TrimSuffix(filepath.Base(tile.Title), filepath.Ext(tile.Title))
	if base == "" || base == "." {
		base = "clip"
	}
	dest := filepath.Join(favDir, fmt.Sprintf("%s-%s%s", base, time.Now().Format("20060102-150405"), ext))
	args := BuildTrimClipArgs(tile.Source, dest, startSec, durSec)
	v.mw.ShowToast(state.Tr("wall.trimClip", "Trim Clip") + "…")
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		err := exec.CommandContext(ctx, ffmpegBin, args...).Run()
		v.app.dispatchUI(func() {
			if err != nil {
				v.mw.ShowToast(state.Tr("wall.trimClip", "Trim Clip") + ": " + err.Error())
				return
			}
			v.mw.ShowToast(state.Tr("screenshot.savedPrefix", "Saved ") + filepath.Base(dest))
		})
	}()
}

func (v *VideoWallView) MuteAll() {
	v.abortAbandonedFade(-1, -1)
	v.activeTileID = ""
	v.lastActiveTileID = ""
	for i := range v.tiles {
		v.tiles[i].IsAudioOn = false
		if i < maxWallSlots && v.slots[i].player != nil {
			v.slots[i].player.SetMute(true)
			v.slots[i].player.SetVolume(100)
		}
	}
	v.updateSlotChrome()
	if v.mw != nil {
		v.mw.RebuildSidebar()
	}
}

// fadeParticipantActions returns which slot indices must be muted & reset when starting a new transition.
func fadeParticipantActions(fadeActive bool, oldFrom, oldTo, nextFrom, nextTo int) (muteIndices []int) {
	if !fadeActive {
		return nil
	}
	if oldFrom >= 0 && oldFrom != nextFrom && oldFrom != nextTo {
		muteIndices = append(muteIndices, oldFrom)
	}
	if oldTo >= 0 && oldTo != oldFrom && oldTo != nextFrom && oldTo != nextTo {
		muteIndices = append(muteIndices, oldTo)
	}
	return muteIndices
}

func (v *VideoWallView) abortAbandonedFade(nextFrom, nextTo int) {
	for _, idx := range fadeParticipantActions(v.fadeActive, v.fadeFromIdx, v.fadeToIdx, nextFrom, nextTo) {
		if idx < maxWallSlots && v.slots[idx].player != nil {
			v.slots[idx].player.SetMute(true)
			v.slots[idx].player.SetVolume(100)
		}
	}
	v.fadeActive = false
	v.fadeFromIdx = -1
	v.fadeToIdx = -1
}

func (v *VideoWallView) SelectAudioTile(id string) {
	prevIdx := -1
	nextIdx := -1
	for i, t := range v.tiles {
		if t.ID == v.activeTileID {
			prevIdx = i
		}
		if t.ID == id {
			nextIdx = i
		}
	}
	// Mute & reset any unfinished prior fade participants (e.g. A->B->C within 400ms).
	v.abortAbandonedFade(prevIdx, nextIdx)
	v.mw.Cinema.PauseForOtherStage()
	v.mw.WebChannel.SetBackgroundPaused(true, true)
	v.wallPaused = false
	v.activeTileID = id
	v.lastActiveTileID = id
	v.lastSwitchAt = time.Now()
	if v.preCueTileID == id {
		v.preCueTileID = ""
	}
	for i := range v.tiles {
		v.tiles[i].IsAudioOn = (i == nextIdx)
		if i < maxWallSlots && v.slots[i].player != nil && v.stageActive {
			v.slots[i].player.SetPaused(false)
		}
	}
	// Trigger smooth 400ms audio crossfade between old & new active tiles when enabled.
	if v.app.Prefs.WallAudioCrossfadeEnabled() && nextIdx >= 0 && prevIdx >= 0 && prevIdx != nextIdx {
		v.fadeFromIdx = prevIdx
		v.fadeToIdx = nextIdx
		v.fadeStartAt = time.Now()
		v.fadeActive = true
	} else {
		for i := range v.tiles {
			if i < maxWallSlots && v.slots[i].player != nil {
				v.slots[i].player.SetVolume(100)
				v.slots[i].player.SetMute(i != nextIdx)
			}
		}
	}
	if v.layout == "stageRail" || v.layout == "spotlight" {
		v.applyLayout(v.layout)
	}
	if v.heroWin != nil && v.heroWin.IsVisible() {
		v.attachActiveToHeroWindow()
	}
	v.updateSlotChrome()
	if nextIdx >= 0 {
		v.app.MPRIS.UpdateState("Playing", v.tiles[nextIdx].Title, "Scena Video Wall", 0, 0, 1.0)
	}
	v.syncSNIPlayback()
	if v.mw != nil {
		v.mw.RebuildSidebar()
	}
}

func (v *VideoWallView) Refresh() {
	if v.activeTileID == "" && len(v.tiles) > 0 {
		v.activeTileID = v.tiles[0].ID
	}
	for i := 0; i < maxWallSlots; i++ {
		s := v.slots[i]
		if i < len(v.tiles) {
			t := v.tiles[i]
			if isUnsupportedWebTile(t.Source) {
				if s.player != nil {
					if s.surface != nil {
						s.surface.SetPlayer(nil)
					}
					s.player.Close()
					s.player = nil
				}
				continue
			}
			if s.player == nil {
				if p, err := mpv.NewCore(480, 270); err == nil {
					if v.app != nil && v.app.BandwidthStore != nil {
						p.SetBandwidthStore(v.app.BandwidthStore)
					}
					p.SetLoop(true)
					paused := !v.stageActive || v.wallPaused
					p.SetMute(!t.IsAudioOn || paused)
					p.SetPaused(paused)
					s.player = p
					s.hasError = false
					if s.surface != nil {
						s.surface.SetPlayer(p)
						if loadErr := s.surface.LoadWhenReady(t.Source, 0); loadErr != nil {
							s.surface.SetPlayer(nil)
							p.Close()
							s.player = nil
							continue
						}
					} else if loadErr := p.Load(t.Source); loadErr != nil {
						p.Close()
						s.player = nil
						continue
					}
					v.loadHeatCurveAsync(i, t.Source)
				}
			}
		} else {
			if s.player != nil {
				if s.surface != nil {
					s.surface.SetPlayer(nil)
				}
				s.player.Close()
				s.player = nil
			} else if s.surface != nil {
				s.surface.Clear()
			}
			s.heatCurve = nil
		}
	}
	v.applyLayout(v.layout)
	v.updateSlotChrome()
	v.syncSNIPlayback()
}

func (v *VideoWallView) Close() {
	if v.timerID != 0 {
		glib.SourceRemove(v.timerID)
		v.timerID = 0
	}
	v.restoreHeroPlayerToWall()
	if v.heroWin != nil {
		v.heroWin.Destroy()
		v.heroWin = nil
	}
	for i := 0; i < maxWallSlots; i++ {
		if v.slots[i].surface != nil {
			v.slots[i].surface.Close()
			v.slots[i].surface = nil
		}
		if v.slots[i].player != nil {
			v.slots[i].player.Close()
			v.slots[i].player = nil
		}
	}
}
