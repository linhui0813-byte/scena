package ui

import (
	"context"
	"fmt"
	"path/filepath"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/extplugin"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

const maxWallSlots = 6

type wallSlot struct {
	card      *gtk.Box
	surface   *VideoSurface
	titleLbl  *gtk.Label
	subLbl    *gtk.Label
	heatLbl   *gtk.Label
	audioBtn  *gtk.Button
	expandBtn *gtk.Button
	clearBtn  *gtk.Button
	player    *mpv.Player
	heatCurve []float64
	onAudio   func(gtk.Button)
	onExpand  func(gtk.Button)
	onClear   func(gtk.Button)
}

type VideoWallView struct {
	Root             *gtk.Box
	app              *AppController
	mw               *MainWindow
	grid             *gtk.Grid
	slots            [maxWallSlots]*wallSlot
	tiles            []models.TubeWallTile
	layout           string
	heatDirector     bool
	lastDirectorTick time.Time
	activeTileID     string
	lastActiveTileID string
	wallPaused       bool
	stageActive      bool
	heroWin          *adw.Window
	heroLbl          *gtk.Label
	layoutDrop       *gtk.DropDown
	heatBtn          *gtk.ToggleButton
	timerID          uint32
	layoutNotify     notifySlot
	onTick           glib.SourceFunc
	onAdd            func(gtk.Button)
	onBookmark       func(gtk.Button)
	onSaveColl       func(gtk.Button)
	onHero           func(gtk.Button)
	onHeatToggle     func(gtk.ToggleButton)
	onMuteAll        func(gtk.Button)
}

func NewVideoWallView(app *AppController, mw *MainWindow) *VideoWallView {
	snap := app.Prefs.Snapshot()
	lay := snap.WallLayout
	if lay == "" {
		lay = "2x2"
	}
	v := &VideoWallView{
		app:          app,
		mw:           mw,
		tiles:        snap.VideoWallTiles,
		layout:       lay,
		heatDirector: snap.HeatDirectorEnabled,
	}
	if len(v.tiles) > maxWallSlots {
		v.tiles = v.tiles[:maxWallSlots]
	}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	root.AddCssClass("scena-wall-root")
	v.Root = root

	barScroll := gtk.NewScrolledWindow()
	barScroll.SetPolicy(gtk.PolicyAutomaticValue, gtk.PolicyNeverValue)
	barScroll.SetPropagateNaturalWidth(false)
	bar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	bar.AddCssClass("scena-toolbar-strip")
	hdr := gtk.NewLabel(state.Tr("nav.tubeWall", "Video Wall"))
	hdr.AddCssClass("heading")
	hdr.SetEllipsize(pango.EllipsizeEndValue)
	hdr.SetHexpand(true)
	hdr.SetXalign(0)
	hdr.SetVisible(false) // Title already shown in AdwHeaderBar above.
	bar.Append(&hdr.Widget)

	layouts := []string{"1x2", "2x2", "2x3", "stageRail"}
	layoutDrop := gtk.NewDropDown(gtk.NewStringList([]string{"1×2", "2×2", "2×3", "Stage+Rail"}), nil)
	for i, l := range layouts {
		if l == lay {
			layoutDrop.SetSelected(uint32(i))
			break
		}
	}
	layoutDrop.SetTooltipText(state.Tr("wall.layout", "Video Wall Layout"))
	setA11yLabel(layoutDrop, state.Tr("wall.layout", "Video Wall Layout"))
	v.layoutDrop = layoutDrop
	v.layoutNotify.watchUint(&layoutDrop.Object, layoutDrop.GetSelected, func(sel uint32) {
		if int(sel) < len(layouts) {
			v.SetLayout(layouts[sel])
		}
	})
	bar.Append(&layoutDrop.Widget)

	heatBtn := gtk.NewToggleButton()
	heatBtn.SetLabel(state.Tr("wall.heatDirector", "Heat Director"))
	heatBtn.SetActive(v.heatDirector)
	heatBtn.SetTooltipText(state.Tr("wall.heatDirector", "Heat Director"))
	setA11yLabel(heatBtn, state.Tr("wall.heatDirector", "Heat Director"))
	v.heatBtn = heatBtn
	v.onHeatToggle = func(b gtk.ToggleButton) {
		v.SetHeatDirector(b.GetActive())
	}
	heatBtn.ConnectToggled(&v.onHeatToggle)
	bar.Append(&heatBtn.Widget)

	bmBtn := gtk.NewButtonFromIconName("bookmark-new-symbolic")
	bmBtn.SetTooltipText(state.Tr("wall.tile.bookmarkActive", "Bookmark active tile"))
	setA11yLabel(bmBtn, state.Tr("wall.tile.bookmarkActive", "Bookmark active tile"))
	v.onBookmark = func(_ gtk.Button) { v.BookmarkActiveTile() }
	bmBtn.ConnectClicked(&v.onBookmark)
	bar.Append(&bmBtn.Widget)

	collBtn := gtk.NewButtonFromIconName("document-save-symbolic")
	collBtn.SetTooltipText(state.Tr("wall.newCollection", "New Collection"))
	setA11yLabel(collBtn, state.Tr("wall.newCollection", "New Collection"))
	v.onSaveColl = func(_ gtk.Button) { v.SaveCollection() }
	collBtn.ConnectClicked(&v.onSaveColl)
	bar.Append(&collBtn.Widget)

	heroBtn := gtk.NewButtonFromIconName("video-display-symbolic")
	heroBtn.SetTooltipText(state.Tr("wall.targetDisplay", "Hero Display"))
	setA11yLabel(heroBtn, state.Tr("wall.targetDisplay", "Hero Display"))
	v.onHero = func(_ gtk.Button) { v.OpenHeroWindow() }
	heroBtn.ConnectClicked(&v.onHero)
	bar.Append(&heroBtn.Widget)

	addBtn := gtk.NewButtonWithLabel(state.Tr("wall.tile.addLocal", "Add Tile…"))
	addBtn.AddCssClass("suggested-action")
	setA11yLabel(addBtn, state.Tr("wall.tile.addLocal", "Add Tile"))
	v.onAdd = func(_ gtk.Button) { v.PromptAddTile() }
	addBtn.ConnectClicked(&v.onAdd)
	bar.Append(&addBtn.Widget)

	muteAll := gtk.NewButtonFromIconName("audio-volume-muted-symbolic")
	muteAll.SetTooltipText(state.Tr("action.mute", "Mute all Video Wall tiles"))
	setA11yLabel(muteAll, state.Tr("action.mute", "Mute all Video Wall tiles"))
	v.onMuteAll = func(_ gtk.Button) { v.MuteAll() }
	muteAll.ConnectClicked(&v.onMuteAll)
	bar.Append(&muteAll.Widget)
	barScroll.SetChild(&bar.Widget)
	root.Append(&barScroll.Widget)

	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	clamp := adw.NewClamp()
	clamp.SetMaximumSize(1360)
	clamp.SetMarginTop(SpaceMD)
	clamp.SetMarginBottom(SpaceLG)
	clamp.SetMarginStart(SpaceMD)
	clamp.SetMarginEnd(SpaceMD)

	grid := gtk.NewGrid()
	grid.SetColumnSpacing(SpaceMD)
	grid.SetRowSpacing(SpaceMD)
	grid.SetColumnHomogeneous(true)
	grid.SetRowHomogeneous(true)
	v.grid = grid

	v.setupFixedSlots()
	v.applyLayout(v.layout)

	clamp.SetChild(&grid.Widget)
	scroller.SetChild(&clamp.Widget)
	root.Append(&scroller.Widget)

	v.Refresh()

	v.onTick = func(_ uintptr) bool {
		if v.stageActive {
			v.renderAllSlots()
			v.runHeatDirector()
		}
		return true
	}
	v.timerID = glib.TimeoutAdd(66, &v.onTick, 0)
	return v
}

func (v *VideoWallView) setupFixedSlots() {
	for i := 0; i < maxWallSlots; i++ {
		v.slots[i] = v.createFixedSlot(i)
	}
}

func (v *VideoWallView) SetLayout(layout string) {
	v.layout = layout
	_ = v.app.Prefs.Update(func(p *models.Preferences) { p.WallLayout = layout })
	v.applyLayout(layout)
}

func (v *VideoWallView) applyLayout(layout string) {
	for i := 0; i < maxWallSlots; i++ {
		if v.slots[i].card.GetParent() != nil {
			v.grid.Remove(&v.slots[i].card.Widget)
		}
		v.slots[i].card.SetVisible(false)
	}
	switch layout {
	case "1x2":
		v.grid.Attach(&v.slots[0].card.Widget, 0, 0, 1, 1)
		v.grid.Attach(&v.slots[1].card.Widget, 1, 0, 1, 1)
		v.slots[0].card.SetVisible(true)
		v.slots[1].card.SetVisible(true)
	case "2x3":
		for i := 0; i < 6; i++ {
			v.grid.Attach(&v.slots[i].card.Widget, int32(i%3), int32(i/3), 1, 1)
			v.slots[i].card.SetVisible(true)
		}
	case "stageRail":
		// Primary hero spans 2x3; side rail holds 3 tiles cleanly (zero grid gap).
		v.grid.Attach(&v.slots[0].card.Widget, 0, 0, 2, 3)
		v.slots[0].card.SetVisible(true)
		for i := 1; i < 4; i++ {
			v.grid.Attach(&v.slots[i].card.Widget, 2, int32(i-1), 1, 1)
			v.slots[i].card.SetVisible(true)
		}
	default: // "2x2"
		for i := 0; i < 4; i++ {
			v.grid.Attach(&v.slots[i].card.Widget, int32(i%2), int32(i/2), 1, 1)
			v.slots[i].card.SetVisible(true)
		}
	}
}

func (v *VideoWallView) SetHeatDirector(on bool) {
	v.heatDirector = on
	if v.heatBtn != nil && v.heatBtn.GetActive() != on {
		v.heatBtn.SetActive(on)
	}
	_ = v.app.Prefs.Update(func(p *models.Preferences) { p.HeatDirectorEnabled = on })
}

func (v *VideoWallView) runHeatDirector() {
	if !v.heatDirector || len(v.tiles) < 2 || time.Since(v.lastDirectorTick) < 5*time.Second {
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
		if !v.app.Prefs.IsPluginEnabled("com.scenaplayer.plugin.ytdlp") {
			return
		}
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
				v.slots[idx].heatLbl.SetText(fmt.Sprintf("Heat %d pts", len(curve)))
				v.slots[idx].heatLbl.SetVisible(true)
			}
		})
	}()
}

func (v *VideoWallView) BookmarkActiveTile() {
	if len(v.tiles) == 0 {
		v.mw.ShowToast("No Video Wall tiles to bookmark")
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
	v.mw.ShowToast(fmt.Sprintf("Bookmarked %s @ %s", bm.Title, formatClock(bm.Position)))
}

func (v *VideoWallView) SaveCollection() {
	if len(v.tiles) == 0 {
		v.mw.ShowToast("No tiles to save in collection")
		return
	}
	srcs := make([]string, len(v.tiles))
	for i, t := range v.tiles {
		srcs[i] = t.Source
	}
	coll := models.WallCollection{
		ID:      fmt.Sprintf("coll-%d", time.Now().UnixNano()),
		Name:    fmt.Sprintf("Wall %s", time.Now().Format("15:04")),
		Sources: srcs,
	}
	_ = v.app.Prefs.Update(func(p *models.Preferences) {
		p.WallCollections = append(p.WallCollections, coll)
	})
	v.mw.ShowToast(fmt.Sprintf("Saved collection %q (%d tiles)", coll.Name, len(srcs)))
}

func (v *VideoWallView) OpenHeroWindow() {
	if v.heroWin == nil {
		win := adw.NewWindow()
		win.SetTitle(state.Tr("wall.targetDisplay", "Hero Display"))
		win.SetDefaultSize(960, 540)
		win.SetHideOnClose(true)
		tv := adw.NewToolbarView()
		hb := adw.NewHeaderBar()
		tv.AddTopBar(&hb.Widget)
		lbl := gtk.NewLabel("Active Video Wall Hero")
		lbl.AddCssClass("title-2")
		v.heroLbl = lbl
		tv.SetContent(&lbl.Widget)
		win.SetContent(&tv.Widget)
		v.heroWin = win
	}
	if v.activeTileID != "" {
		for _, t := range v.tiles {
			if t.ID == v.activeTileID {
				v.heroLbl.SetText("Hero: " + t.Title)
				break
			}
		}
	}
	v.heroWin.Present()
}

func isUnsupportedWebTile(source string) bool {
	low := strings.ToLower(strings.TrimSpace(source))
	if strings.HasPrefix(low, "web:") || strings.HasPrefix(low, "webchannel:") {
		return true
	}
	return false
}

func (v *VideoWallView) createFixedSlot(idx int) *wallSlot {
	s := &wallSlot{}
	card := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	card.AddCssClass("scena-wall-tile")
	s.card = card

	surface := NewLabeledVideoSurface(fmt.Sprintf("videowall-%d", idx), nil)
	surface.Stack.SetSizeRequest(140, 100)
	surface.Stack.AddCssClass("scena-wall-canvas")
	surface.OnStateChanged = func(_ string) {
		v.updateSlotChrome()
	}
	s.surface = surface
	card.Append(&surface.Stack.Widget)

	metaRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	textBox := gtk.NewBox(gtk.OrientationVerticalValue, 2)
	textBox.SetHexpand(true)
	tLbl := gtk.NewLabel(state.Tr("wall.tile.emptySlot", "Empty Slot"))
	tLbl.SetXalign(0)
	tLbl.SetEllipsize(pango.EllipsizeEndValue)
	tLbl.AddCssClass("heading")
	tLbl.AddCssClass("scena-wall-title")
	sLbl := gtk.NewLabel(state.Tr("wall.tile.addLocal", "Add Tile…"))
	sLbl.SetXalign(0)
	sLbl.SetEllipsize(pango.EllipsizeEndValue)
	sLbl.AddCssClass("caption")
	sLbl.AddCssClass("scena-wall-dim")
	hLbl := gtk.NewLabel("")
	hLbl.AddCssClass("scena-heat-pill")
	hLbl.SetHalign(gtk.AlignStartValue)
	hLbl.SetVisible(false)
	s.titleLbl = tLbl
	s.subLbl = sLbl
	s.heatLbl = hLbl
	textBox.Append(&tLbl.Widget)
	textBox.Append(&sLbl.Widget)
	textBox.Append(&hLbl.Widget)
	metaRow.Append(&textBox.Widget)

	audioBtn := gtk.NewButtonFromIconName("audio-volume-muted-symbolic")
	audioBtn.SetTooltipText("Toggle active audio for this tile")
	setA11yLabel(audioBtn, "Toggle tile audio")
	audioBtn.AddCssClass("flat")
	s.onAudio = func(_ gtk.Button) {
		if idx < len(v.tiles) {
			v.SelectAudioTile(v.tiles[idx].ID)
		}
	}
	audioBtn.ConnectClicked(&s.onAudio)
	s.audioBtn = audioBtn
	metaRow.Append(&audioBtn.Widget)

	expandBtn := gtk.NewButtonFromIconName("view-fullscreen-symbolic")
	expandBtn.SetTooltipText(state.Tr("action.expandToCinema", "Open tile in Cinema Player"))
	setA11yLabel(expandBtn, state.Tr("action.expandToCinema", "Open tile in Cinema Player"))
	expandBtn.AddCssClass("flat")
	s.onExpand = func(_ gtk.Button) {
		if idx < len(v.tiles) && v.tiles[idx].Source != "" {
			if isUnsupportedWebTile(v.tiles[idx].Source) {
				v.mw.ShowToast("Web tiles must be opened via their WebChannel sidebar item (CEF required).")
				return
			}
			v.mw.PlayInCinema(v.tiles[idx].Source, v.tiles[idx].Title, "", 0)
		}
	}
	expandBtn.ConnectClicked(&s.onExpand)
	s.expandBtn = expandBtn
	metaRow.Append(&expandBtn.Widget)

	clearBtn := gtk.NewButtonFromIconName("edit-clear-symbolic")
	clearBtn.SetTooltipText("Remove tile from Video Wall")
	setA11yLabel(clearBtn, "Remove tile")
	clearBtn.AddCssClass("flat")
	s.onClear = func(_ gtk.Button) { v.RemoveTile(idx) }
	clearBtn.ConnectClicked(&s.onClear)
	s.clearBtn = clearBtn
	metaRow.Append(&clearBtn.Widget)

	card.Append(&metaRow.Widget)
	return s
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
		v.app.SNI.SetStatusText("Paused · Video Wall")
	} else {
		v.app.MPRIS.UpdateState("Playing", activeTitle, "Scena Video Wall", 0, 0, 1.0)
		v.app.SNI.SetStatusText("Playing · Video Wall")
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
	v.app.SNI.SetStatusText(state.Tr("app.tagline", "Media Theater"))
}

func (v *VideoWallView) PromptAddTile() {
	if len(v.tiles) >= maxWallSlots {
		v.mw.ShowToast("Video Wall supports up to 6 active tiles.")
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
		v.mw.ShowToast("Failed to save Video Wall tile: " + err.Error())
		return
	}
	v.tiles = next
	v.Refresh()
}

func (v *VideoWallView) RemoveTile(idx int) {
	if idx < 0 || idx >= len(v.tiles) {
		return
	}
	next := append([]models.TubeWallTile(nil), v.tiles[:idx]...)
	next = append(next, v.tiles[idx+1:]...)
	if err := v.app.Prefs.Update(func(p *models.Preferences) { p.VideoWallTiles = next }); err != nil {
		v.mw.ShowToast("Failed to remove tile: " + err.Error())
		return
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
	v.tiles = next
	v.Refresh()
}

func (v *VideoWallView) MuteAll() {
	v.activeTileID = ""
	v.lastActiveTileID = ""
	for i := range v.tiles {
		v.tiles[i].IsAudioOn = false
		if i < maxWallSlots && v.slots[i].player != nil {
			v.slots[i].player.SetMute(true)
		}
	}
	v.updateSlotChrome()
}

func (v *VideoWallView) SelectAudioTile(id string) {
	v.mw.Cinema.PauseForOtherStage()
	v.mw.WebChannel.SetBackgroundPaused(true, true)
	v.wallPaused = false
	v.activeTileID = id
	v.lastActiveTileID = id
	for i := range v.tiles {
		on := v.tiles[i].ID == id
		v.tiles[i].IsAudioOn = on
		if i < maxWallSlots && v.slots[i].player != nil {
			v.slots[i].player.SetMute(!on)
			if v.stageActive {
				v.slots[i].player.SetPaused(false)
			}
		}
	}
	v.updateSlotChrome()
	for _, t := range v.tiles {
		if t.ID == id {
			if v.heroLbl != nil {
				v.heroLbl.SetText("Hero: " + t.Title)
			}
			v.app.MPRIS.UpdateState("Playing", t.Title, "Scena Video Wall", 0, 0, 1.0)
			v.app.SNI.SetStatusText("Video Wall · " + t.Title)
			break
		}
	}
}

func (v *VideoWallView) Refresh() {
	for i := 0; i < maxWallSlots; i++ {
		s := v.slots[i]
		if i < len(v.tiles) {
			t := v.tiles[i]
			// Fail closed for web tiles: never pass web: URIs into libmpv.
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
					p.SetLoop(true)
					paused := !v.stageActive || v.wallPaused
					p.SetMute(!t.IsAudioOn || paused)
					p.SetPaused(paused)
					s.player = p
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
					t.IsPlaying = !paused
					v.tiles[i] = t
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
			s.heatLbl.SetVisible(false)
		}
	}
	v.updateSlotChrome()
}

func (v *VideoWallView) updateSlotChrome() {
	for i := 0; i < maxWallSlots; i++ {
		s := v.slots[i]
		if i < len(v.tiles) {
			t := v.tiles[i]
			s.titleLbl.SetText(t.Title)
			if isUnsupportedWebTile(t.Source) {
				s.subLbl.SetText("UNSUPPORTED on mpv tile (open via WebChannel)")
				s.card.RemoveCssClass("scena-wall-tile-active")
				s.card.AddCssClass("scena-wall-tile")
				s.audioBtn.SetSensitive(false)
				s.expandBtn.SetSensitive(true)
				s.clearBtn.SetSensitive(true)
				continue
			}
			backend := "pending"
			if s.surface != nil {
				backend = s.surface.RenderBackend()
			}
			_ = backend
			if t.IsAudioOn {
				s.card.RemoveCssClass("scena-wall-tile")
				s.card.AddCssClass("scena-wall-tile-active")
				s.subLbl.SetText(state.Tr("nav.unmuteSource", "Audio ON"))
				s.audioBtn.SetIconName("audio-volume-high-symbolic")
				s.audioBtn.AddCssClass("suggested-action")
			} else {
				s.card.RemoveCssClass("scena-wall-tile-active")
				s.card.AddCssClass("scena-wall-tile")
				if s.player != nil {
					s.subLbl.SetText(state.Tr("nav.muteSource", "Muted"))
				} else {
					s.subLbl.SetText(state.Tr("status.ready", "Ready"))
				}
				s.audioBtn.SetIconName("audio-volume-muted-symbolic")
				s.audioBtn.RemoveCssClass("suggested-action")
			}
			s.audioBtn.SetSensitive(true)
			s.expandBtn.SetSensitive(true)
			s.clearBtn.SetSensitive(true)
		} else {
			s.card.RemoveCssClass("scena-wall-tile-active")
			s.card.AddCssClass("scena-wall-tile")
			s.titleLbl.SetText(fmt.Sprintf("%s %d", state.Tr("wall.tile.emptySlot", "Empty Slot"), i+1))
			s.subLbl.SetText(state.Tr("wall.tile.addLocal", "Add Tile…"))
			s.audioBtn.SetIconName("audio-volume-muted-symbolic")
			s.audioBtn.RemoveCssClass("suggested-action")
			s.audioBtn.SetSensitive(false)
			s.expandBtn.SetSensitive(false)
			s.clearBtn.SetSensitive(false)
		}
	}
}

func (v *VideoWallView) renderAllSlots() {
	for i := 0; i < len(v.tiles) && i < maxWallSlots; i++ {
		s := v.slots[i]
		if s.player == nil || s.surface == nil {
			continue
		}
		if ev := s.player.PollEvents(); ev.ErrorMsg != "" {
			s.subLbl.SetText("Load error: " + ev.ErrorMsg)
			continue
		}
		s.surface.Present(false)
	}
}

func (v *VideoWallView) Close() {
	if v.timerID != 0 {
		glib.SourceRemove(v.timerID)
		v.timerID = 0
	}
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
