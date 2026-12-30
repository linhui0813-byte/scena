package ui

import (
	"fmt"
	"path/filepath"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

const maxWallSlots = 4

type wallSlot struct {
	card      *gtk.Box
	pic       *gtk.Picture
	hasFrame  bool
	titleLbl  *gtk.Label
	subLbl    *gtk.Label
	audioBtn  *gtk.Button
	expandBtn *gtk.Button
	clearBtn  *gtk.Button
	player    *mpv.Player
	onAudio   func(gtk.Button)
	onExpand  func(gtk.Button)
	onClear   func(gtk.Button)
}

type VideoWallView struct {
	Root         *gtk.Box
	app          *AppController
	mw           *MainWindow
	grid         *gtk.Grid
	slots        [maxWallSlots]*wallSlot
	tiles            []models.TubeWallTile
	activeTileID     string
	lastActiveTileID string
	wallPaused       bool
	stageActive      bool
	timerID          uint32
	onTick       glib.SourceFunc
	onAdd        func(gtk.Button)
	onMuteAll    func(gtk.Button)
}

func NewVideoWallView(app *AppController, mw *MainWindow) *VideoWallView {
	v := &VideoWallView{
		app:   app,
		mw:    mw,
		tiles: app.Prefs.Snapshot().VideoWallTiles,
	}
	if len(v.tiles) > maxWallSlots {
		v.tiles = v.tiles[:maxWallSlots]
	}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	bar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	bar.AddCssClass("scena-toolbar-strip")
	hdr := gtk.NewLabel("Video Wall")
	hdr.AddCssClass("heading")
	hdr.SetEllipsize(pango.EllipsizeEndValue)
	hdr.SetHexpand(true)
	hdr.SetXalign(0)
	bar.Append(&hdr.Widget)

	addBtn := gtk.NewButtonWithLabel("Add Video Tile…")
	addBtn.AddCssClass("suggested-action")
	v.onAdd = func(_ gtk.Button) { v.PromptAddTile() }
	addBtn.ConnectClicked(&v.onAdd)
	bar.Append(&addBtn.Widget)

	muteAll := gtk.NewButtonFromIconName("audio-volume-muted-symbolic")
	muteAll.SetTooltipText(state.Tr("action.mute", "Mute all Video Wall tiles"))
	v.onMuteAll = func(_ gtk.Button) { v.MuteAll() }
	muteAll.ConnectClicked(&v.onMuteAll)
	bar.Append(&muteAll.Widget)
	root.Append(&bar.Widget)

	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)

	clamp := adw.NewClamp()
	clamp.SetMaximumSize(1280)
	clamp.SetMarginTop(SpaceLG)
	clamp.SetMarginBottom(SpaceXL)
	clamp.SetMarginStart(SpaceLG)
	clamp.SetMarginEnd(SpaceLG)

	grid := gtk.NewGrid()
	grid.SetColumnSpacing(SpaceMD)
	grid.SetRowSpacing(SpaceMD)
	grid.SetColumnHomogeneous(true)
	grid.SetRowHomogeneous(true)
	v.grid = grid

	// Allocate 4 fixed slots ONCE (zero per-refresh callback allocations!).
	v.setupFixedSlots()

	clamp.SetChild(&grid.Widget)
	scroller.SetChild(&clamp.Widget)
	root.Append(&scroller.Widget)

	v.Refresh()

	v.onTick = func(_ uintptr) bool {
		if v.stageActive {
			v.renderAllSlots()
		}
		return true
	}
	v.timerID = glib.TimeoutAdd(66, &v.onTick, 0)
	return v
}

func (v *VideoWallView) setupFixedSlots() {
	v.slots[0] = v.createFixedSlot(0)
	v.slots[1] = v.createFixedSlot(1)
	v.slots[2] = v.createFixedSlot(2)
	v.slots[3] = v.createFixedSlot(3)
	v.grid.Attach(&v.slots[0].card.Widget, 0, 0, 1, 1)
	v.grid.Attach(&v.slots[1].card.Widget, 1, 0, 1, 1)
	v.grid.Attach(&v.slots[2].card.Widget, 0, 1, 1, 1)
	v.grid.Attach(&v.slots[3].card.Widget, 1, 1, 1, 1)
}

func (v *VideoWallView) createFixedSlot(idx int) *wallSlot {
	s := &wallSlot{}
	card := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	card.AddCssClass("scena-wall-tile")
	s.card = card

	pic := gtk.NewPicture()
	pic.SetCanShrink(true)
	pic.SetHexpand(true)
	pic.SetVexpand(true)
	pic.SetSizeRequest(260, 160)
	pic.SetContentFit(gtk.ContentFitContainValue)
	pic.AddCssClass("scena-wall-canvas")
	s.pic = pic
	card.Append(&pic.Widget)

	metaRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	textBox := gtk.NewBox(gtk.OrientationVerticalValue, 2)
	textBox.SetHexpand(true)
	tLbl := gtk.NewLabel("Empty Slot")
	tLbl.SetXalign(0)
	tLbl.AddCssClass("heading")
	sLbl := gtk.NewLabel("Add a local video file to start")
	sLbl.SetXalign(0)
	sLbl.AddCssClass("caption")
	sLbl.AddCssClass("dim-label")
	s.titleLbl = tLbl
	s.subLbl = sLbl
	textBox.Append(&tLbl.Widget)
	textBox.Append(&sLbl.Widget)
	metaRow.Append(&textBox.Widget)

	audioBtn := gtk.NewButtonFromIconName("audio-volume-muted-symbolic")
	audioBtn.SetTooltipText("Toggle active audio for this tile")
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
	expandBtn.AddCssClass("flat")
	s.onExpand = func(_ gtk.Button) {
		if idx < len(v.tiles) && v.tiles[idx].Source != "" {
			v.mw.PlayInCinema(v.tiles[idx].Source, v.tiles[idx].Title, "", 0)
		}
	}
	expandBtn.ConnectClicked(&s.onExpand)
	s.expandBtn = expandBtn
	metaRow.Append(&expandBtn.Widget)

	clearBtn := gtk.NewButtonFromIconName("edit-clear-symbolic")
	clearBtn.SetTooltipText("Remove tile from Video Wall")
	clearBtn.AddCssClass("flat")
	s.onClear = func(_ gtk.Button) {
		v.RemoveTile(idx)
	}
	clearBtn.ConnectClicked(&s.onClear)
	s.clearBtn = clearBtn
	metaRow.Append(&clearBtn.Widget)

	card.Append(&metaRow.Widget)
	return s
}

// SetStageActive pauses & mutes all Video Wall tiles when leaving the view (P1-7).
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

// SetPaused pauses/resumes all live wall tiles while preserving lastActiveTileID and publishing MPRIS state.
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
	if activeTitle == "" {
		for _, t := range v.tiles {
			if t.ID == v.lastActiveTileID || t.ID == v.activeTileID {
				activeTitle = t.Title
				break
			}
		}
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

// TogglePlayPause toggles playback state across wall tiles (used by MPRIS2/SNI).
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

// Stop pauses and mutes all wall tiles cleanly while remembering lastActiveTileID.
func (v *VideoWallView) Stop() {
	v.SetPaused(true)
	v.app.MPRIS.UpdateState("Stopped", "", "", 0, 0, 1.0)
	v.app.SNI.SetStatusText("Media Theater")
}

func (v *VideoWallView) ToggleActiveAudioMute() {
	if len(v.tiles) == 0 {
		return
	}
	if v.activeTileID != "" {
		v.lastActiveTileID = v.activeTileID
		v.MuteAll()
		return
	}
	target := v.lastActiveTileID
	if target == "" {
		target = v.tiles[0].ID
	}
	v.SelectAudioTile(target)
}

func (v *VideoWallView) PromptAddTile() {
	if len(v.tiles) >= maxWallSlots {
		v.mw.ShowToast("Video Wall supports up to 4 active tiles.")
		return
	}
	dlg := gtk.NewFileDialog()
	dlg.SetTitle("Add Video Wall Tile")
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
		Subtitle:   "libmpv preview · muted",
		IsAudioOn:  false,
		IsPlaying:  false,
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
			v.app.MPRIS.UpdateState("Playing", t.Title, "Scena Video Wall", 0, 0, 1.0)
			v.app.SNI.SetStatusText("Video Wall · " + t.Title)
			break
		}
	}
}

func clearPicturePaintable(pic *gtk.Picture) {
	// Pass a typed nil *gdk.MemoryTexture instead of untyped nil: puregotk calls
	// PaintableVar.GoPointer() unconditionally, and (*gdk.MemoryTexture).GoPointer()
	// safely returns 0 (NULL) for nil receivers.
	var empty *gdk.MemoryTexture
	pic.SetPaintable(empty)
}

func (v *VideoWallView) Refresh() {
	for i := 0; i < maxWallSlots; i++ {
		s := v.slots[i]
		if i < len(v.tiles) {
			t := v.tiles[i]
			if s.player == nil {
				if p, err := mpv.New(480, 270); err == nil {
					p.SetLoop(true)
					paused := !v.stageActive || v.wallPaused
					p.SetMute(!t.IsAudioOn || paused)
					p.SetPaused(paused)
					if loadErr := p.Load(t.Source); loadErr == nil {
						s.player = p
						t.IsPlaying = !paused
						v.tiles[i] = t
					} else {
						p.Close()
					}
				}
			}
		} else {
			if s.player != nil {
				s.player.Close()
				s.player = nil
			}
			if s.hasFrame {
				clearPicturePaintable(s.pic)
				s.hasFrame = false
			}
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
			if t.IsAudioOn {
				s.card.RemoveCssClass("scena-wall-tile")
				s.card.AddCssClass("scena-wall-tile-active")
				s.subLbl.SetText("libmpv live · Audio ON")
				s.audioBtn.SetIconName("audio-volume-high-symbolic")
				s.audioBtn.AddCssClass("suggested-action")
			} else {
				s.card.RemoveCssClass("scena-wall-tile-active")
				s.card.AddCssClass("scena-wall-tile")
				if s.player != nil {
					s.subLbl.SetText("libmpv live · Muted")
				} else {
					s.subLbl.SetText("Standby · unavailable")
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
			s.titleLbl.SetText(fmt.Sprintf("Empty Slot %d", i+1))
			s.subLbl.SetText("Click Add Video Tile… to load media")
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
		if s.player == nil {
			continue
		}
		if ev := s.player.PollEvents(); ev.ErrorMsg != "" {
			s.subLbl.SetText("Load error: " + ev.ErrorMsg)
			continue
		}
		rgba, w, h, stride, ok := s.player.RenderFrame(false)
		if !ok || len(rgba) == 0 || w <= 0 || h <= 0 {
			continue
		}
		bytes := glib.NewBytes(rgba, uint(len(rgba)))
		tex := gdk.NewMemoryTexture(int32(w), int32(h), gdk.MemoryR8g8b8a8Value, bytes, uint(stride))
		s.pic.SetPaintable(tex)
		s.hasFrame = true
		tex.Unref()
		bytes.Unref()
	}
}

func (v *VideoWallView) Close() {
	if v.timerID != 0 {
		glib.SourceRemove(v.timerID)
		v.timerID = 0
	}
	for i := 0; i < maxWallSlots; i++ {
		if v.slots[i].player != nil {
			v.slots[i].player.Close()
			v.slots[i].player = nil
		}
	}
}
