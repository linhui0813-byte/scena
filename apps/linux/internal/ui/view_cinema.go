package ui

import (
	"fmt"
	"math"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type CinemaView struct {
	Root            *gtk.Box
	app             *AppController
	mw              *MainWindow
	player          *mpv.Player
	playerErr       string
	picture         *gtk.Picture
	subLabel        *gtk.Label
	titleLabel      *gtk.Label
	timeLabel       *gtk.Label
	seekScale       *gtk.Scale
	playBtn         *gtk.Button
	loopBtn         *gtk.ToggleButton
	speedDrop       *gtk.DropDown
	volScale        *gtk.Scale
	stageStack      *gtk.Stack
	cues            []coreabi.SubtitleCue
	activeTitle     string
	activeURI       string
	activeEntryID   string
	queue           []string
	queueIdx        int
	timerID         uint32
	ignoreSeek      bool
	suppressPersist bool
	isSeeking       bool
	lastUserSeekAt  time.Time
	isPlaying       bool
	lastHistorySec  float64

	// Saved callbacks (purego maxCB safety).
	speedNotify   notifySlot
	onTick        glib.SourceFunc
	onPlay        func(gtk.Button)
	onBack10      func(gtk.Button)
	onFwd10       func(gtk.Button)
	onFull        func(gtk.Button)
	onOpenFile    func(gtk.Button)
	onLoadSub     func(gtk.Button)
	onLoop        func(gtk.ToggleButton)
	onSeek        func(gtk.Range)
	onSeekChange  func(gtk.Range, gtk.ScrollType, float64) bool
	onSeekPressed func(gtk.GestureClick, int32, float64, float64)
	onSeekRelease func(gtk.GestureClick, int32, float64, float64)
	onVol         func(gtk.Range)
	onDblClick    func(gtk.GestureClick, int32, float64, float64)
}

func NewCinemaView(app *AppController, mw *MainWindow) *CinemaView {
	v := &CinemaView{
		app: app,
		mw:  mw,
	}

	if p, err := mpv.New(960, 540); err != nil {
		v.playerErr = err.Error()
	} else {
		v.player = p
		snap := app.Prefs.Snapshot()
		p.SetVolume(snap.Volume * 100.0)
		p.SetSpeed(snap.PlaybackSpeed)
		p.SetLoop(snap.LoopEnabled)
	}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	// Top inline header bar for media title & quick actions.
	infoBar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	infoBar.AddCssClass("scena-toolbar-strip")
	titleLbl := gtk.NewLabel("Ready to Play — libmpv.so.2")
	titleLbl.SetXalign(0)
	titleLbl.SetEllipsize(pango.EllipsizeEndValue)
	titleLbl.SetHexpand(true)
	titleLbl.AddCssClass("heading")
	v.titleLabel = titleLbl
	infoBar.Append(&titleLbl.Widget)

	openBtn := gtk.NewButtonFromIconName("document-open-symbolic")
	openBtn.SetTooltipText(state.Tr("action.openFile", "Open video or audio file"))
	v.onOpenFile = func(_ gtk.Button) { mw.PromptOpenMediaFile() }
	openBtn.ConnectClicked(&v.onOpenFile)
	infoBar.Append(&openBtn.Widget)

	subBtn := gtk.NewButtonFromIconName("media-view-subtitles-symbolic")
	subBtn.SetTooltipText("Load external subtitle (.srt / .vtt / .ass)")
	v.onLoadSub = func(_ gtk.Button) { v.PromptSubtitleFile() }
	subBtn.ConnectClicked(&v.onLoadSub)
	infoBar.Append(&subBtn.Widget)

	root.Append(&infoBar.Widget)

	// Video stage overlay: GtkPicture (GdkMemoryTexture from libmpv SW render) + Subtitle overlay.
	stageStack := gtk.NewStack()
	stageStack.SetVexpand(true)
	stageStack.SetHexpand(true)
	v.stageStack = stageStack

	overlay := gtk.NewOverlay()
	overlay.AddCssClass("scena-stage-frame")
	overlay.SetMarginTop(SpaceMD)
	overlay.SetMarginBottom(SpaceSM)
	overlay.SetMarginStart(SpaceMD)
	overlay.SetMarginEnd(SpaceMD)
	overlay.SetVexpand(true)
	overlay.SetHexpand(true)

	pic := gtk.NewPicture()
	pic.SetCanShrink(true)
	pic.SetHexpand(true)
	pic.SetVexpand(true)
	pic.SetContentFit(gtk.ContentFitContainValue)
	v.picture = pic

	// Double-click toggles fullscreen cleanly.
	dbl := gtk.NewGestureClick()
	dbl.SetButton(1)
	v.onDblClick = func(_ gtk.GestureClick, nPress int32, _ float64, _ float64) {
		if nPress == 2 {
			if mw.Win.IsFullscreen() {
				mw.Win.Unfullscreen()
			} else {
				mw.Win.Fullscreen()
			}
		}
	}
	dbl.ConnectPressed(&v.onDblClick)
	pic.AddController(&dbl.EventController)

	overlay.SetChild(&pic.Widget)

	subLbl := gtk.NewLabel("")
	subLbl.AddCssClass("scena-subtitle-overlay")
	subLbl.SetHalign(gtk.AlignCenterValue)
	subLbl.SetValign(gtk.AlignEndValue)
	subLbl.SetJustify(gtk.JustifyCenterValue)
	subLbl.SetWrap(true)
	subLbl.SetVisible(false)
	v.subLabel = subLbl
	overlay.AddOverlay(&subLbl.Widget)

	emptyBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	emptyBox.SetValign(gtk.AlignCenterValue)
	emptyBox.SetHalign(gtk.AlignCenterValue)
	emptyIcon := gtk.NewImageFromIconName("media-playback-start-symbolic")
	emptyIcon.SetPixelSize(48)
	emptyTitle := gtk.NewLabel("Cinema Stage Ready")
	emptyTitle.AddCssClass("title-2")
	emptyDesc := gtk.NewLabel("Open a file or select media from Local Media / Podcasts. Space plays/pauses; double-click toggles fullscreen.")
	emptyDesc.AddCssClass("dim-label")
	emptyDesc.SetWrap(true)
	emptyDesc.SetJustify(gtk.JustifyCenterValue)
	emptyDesc.SetMaxWidthChars(48)
	if v.playerErr != "" {
		emptyDesc.SetText("libmpv unavailable: " + v.playerErr)
	}
	emptyBox.Append(&emptyIcon.Widget)
	emptyBox.Append(&emptyTitle.Widget)
	emptyBox.Append(&emptyDesc.Widget)

	stageStack.AddNamed(&emptyBox.Widget, "empty")
	stageStack.AddNamed(&overlay.Widget, "video")
	stageStack.SetVisibleChildName("empty")
	root.Append(&stageStack.Widget)

	// Transport bar.
	transport := gtk.NewBox(gtk.OrientationVerticalValue, SpaceXS)
	transport.AddCssClass("scena-transport-bar")

	seekRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	seek := gtk.NewScaleWithRange(gtk.OrientationHorizontalValue, 0, 100, 0.5)
	seek.SetDrawValue(false)
	seek.SetHexpand(true)
	v.seekScale = seek

	// Drag guard prevents 33ms tick() from fighting user knob drags (P1-10).
	seekClick := gtk.NewGestureClick()
	seekClick.SetButton(1)
	v.onSeekPressed = func(_ gtk.GestureClick, _ int32, _ float64, _ float64) {
		v.isSeeking = true
	}
	v.onSeekRelease = func(_ gtk.GestureClick, _ int32, _ float64, _ float64) {
		v.isSeeking = false
		v.lastUserSeekAt = time.Now()
		if v.player != nil {
			v.player.SeekAbsolute(seek.GetValue())
		}
	}
	seekClick.ConnectPressed(&v.onSeekPressed)
	seekClick.ConnectReleased(&v.onSeekRelease)
	seek.AddController(&seekClick.EventController)

	v.onSeekChange = func(_ gtk.Range, _ gtk.ScrollType, value float64) bool {
		v.lastUserSeekAt = time.Now()
		if v.player != nil && !v.isSeeking {
			v.player.SeekAbsolute(value)
		}
		return false
	}
	seek.ConnectChangeValue(&v.onSeekChange)

	v.onSeek = func(r gtk.Range) {
		if v.ignoreSeek || v.player == nil || v.isSeeking {
			return
		}
		v.lastUserSeekAt = time.Now()
		v.player.SeekAbsolute(r.GetValue())
	}
	seek.ConnectValueChanged(&v.onSeek)

	timeLbl := gtk.NewLabel("00:00 / 00:00")
	timeLbl.AddCssClass("caption")
	timeLbl.AddCssClass("numeric")
	v.timeLabel = timeLbl
	seekRow.Append(&seek.Widget)
	seekRow.Append(&timeLbl.Widget)
	transport.Append(&seekRow.Widget)

	ctrlRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)

	backBtn := gtk.NewButtonFromIconName("media-seek-backward-symbolic")
	backBtn.SetTooltipText(state.Tr("action.skipBack", "Skip back 10 seconds"))
	v.onBack10 = func(_ gtk.Button) { v.SeekRelative(-10) }
	backBtn.ConnectClicked(&v.onBack10)

	playBtn := gtk.NewButtonFromIconName("media-playback-start-symbolic")
	playBtn.SetTooltipText(state.Tr("action.play", "Play / Pause (Space)"))
	playBtn.AddCssClass("suggested-action")
	v.playBtn = playBtn
	v.onPlay = func(_ gtk.Button) { v.TogglePlayPause() }
	playBtn.ConnectClicked(&v.onPlay)

	fwdBtn := gtk.NewButtonFromIconName("media-seek-forward-symbolic")
	fwdBtn.SetTooltipText(state.Tr("action.skipForward", "Skip forward 10 seconds"))
	v.onFwd10 = func(_ gtk.Button) { v.SeekRelative(10) }
	fwdBtn.ConnectClicked(&v.onFwd10)

	loopBtn := gtk.NewToggleButton()
	loopBtn.SetIconName("media-playlist-repeat-symbolic")
	loopBtn.SetTooltipText(state.Tr("action.loop", "Loop active media"))
	v.suppressPersist = true
	loopBtn.SetActive(app.Prefs.Snapshot().LoopEnabled)
	v.loopBtn = loopBtn
	v.onLoop = func(b gtk.ToggleButton) {
		v.SetLoop(b.GetActive())
	}
	loopBtn.ConnectToggled(&v.onLoop)

	speeds := gtk.NewStringList([]string{"0.75x", "1.0x", "1.25x", "1.5x", "2.0x"})
	speedVals := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
	speedDrop := gtk.NewDropDown(speeds, nil)
	speedDrop.SetSelected(speedIndex(app.Prefs.Snapshot().PlaybackSpeed, speedVals))
	speedDrop.SetTooltipText("Playback speed")
	v.speedNotify.watchUint(&speedDrop.Object, speedDrop.GetSelected, func(sel uint32) {
		if int(sel) >= 0 && int(sel) < len(speedVals) {
			v.SetSpeed(speedVals[sel])
		}
	})
	v.speedDrop = speedDrop

	volIcon := gtk.NewImageFromIconName("audio-volume-medium-symbolic")
	volScale := gtk.NewScaleWithRange(gtk.OrientationHorizontalValue, 0, 150, 1)
	volScale.SetDrawValue(false)
	volScale.SetSizeRequest(100, -1)
	volScale.SetValue(app.Prefs.Snapshot().Volume * 100.0)
	v.volScale = volScale
	v.onVol = func(r gtk.Range) {
		val := r.GetValue()
		if v.player != nil {
			v.player.SetVolume(val)
		}
		if !v.suppressPersist {
			_ = v.app.Prefs.Update(func(p *models.Preferences) { p.Volume = val / 100.0 })
		}
	}
	volScale.ConnectValueChanged(&v.onVol)
	v.suppressPersist = false

	fullBtn := gtk.NewButtonFromIconName("view-fullscreen-symbolic")
	fullBtn.SetTooltipText(state.Tr("action.enterFullScreen", "Toggle fullscreen (double-click video)"))
	v.onFull = func(_ gtk.Button) {
		if mw.Win.IsFullscreen() {
			mw.Win.Unfullscreen()
		} else {
			mw.Win.Fullscreen()
		}
	}
	fullBtn.ConnectClicked(&v.onFull)

	spacer := gtk.NewBox(gtk.OrientationHorizontalValue, 0)
	spacer.SetHexpand(true)

	ctrlRow.Append(&backBtn.Widget)
	ctrlRow.Append(&playBtn.Widget)
	ctrlRow.Append(&fwdBtn.Widget)
	ctrlRow.Append(&loopBtn.Widget)
	ctrlRow.Append(&speedDrop.Widget)
	ctrlRow.Append(&spacer.Widget)
	ctrlRow.Append(&volIcon.Widget)
	ctrlRow.Append(&volScale.Widget)
	ctrlRow.Append(&fullBtn.Widget)
	transport.Append(&ctrlRow.Widget)
	root.Append(&transport.Widget)

	v.onTick = func(_ uintptr) bool {
		v.tick()
		return true
	}
	v.timerID = glib.TimeoutAdd(33, &v.onTick, 0)

	return v
}

func speedIndex(val float64, vals []float64) uint32 {
	for i, s := range vals {
		if s == val {
			return uint32(i)
		}
	}
	return 1
}

func (v *CinemaView) SetQueue(paths []string, idx int) {
	v.queue = append([]string(nil), paths...)
	v.queueIdx = idx
}

func (v *CinemaView) NextTrackInQueue() {
	if len(v.queue) == 0 || v.queueIdx+1 >= len(v.queue) {
		return
	}
	v.queueIdx++
	v.OpenMedia(v.queue[v.queueIdx], "", "", 0)
}

func (v *CinemaView) PrevTrackInQueue() {
	if len(v.queue) == 0 || v.queueIdx <= 0 {
		return
	}
	v.queueIdx--
	v.OpenMedia(v.queue[v.queueIdx], "", "", 0)
}

func (v *CinemaView) SetVolumePercent(pct float64) {
	if pct < 0 {
		pct = 0
	}
	if pct > 150 {
		pct = 150
	}
	if v.player != nil {
		v.player.SetVolume(pct)
	}
	if v.volScale != nil {
		v.volScale.SetValue(pct)
	}
}

func (v *CinemaView) SeekAbsolute(sec float64) {
	if v.player != nil {
		v.player.SeekAbsolute(sec)
	}
}

func (v *CinemaView) OpenMedia(uriOrPath, title, subtitlePath string, seekSec float64) {
	if v.player == nil {
		v.mw.ShowToast("libmpv unavailable: " + v.playerErr)
		return
	}
	if title == "" {
		title = filepath.Base(uriOrPath)
	}
	v.activeTitle = title
	v.activeURI = uriOrPath
	v.lastHistorySec = -1
	v.titleLabel.SetText(title)
	v.cues = nil
	v.subLabel.SetVisible(false)

	if err := v.player.Load(uriOrPath); err != nil {
		v.mw.ShowToast("Failed to load media: " + err.Error())
		return
	}
	v.player.SetPaused(false)
	if seekSec > 0 {
		v.player.SeekAbsolute(seekSec)
	}
	v.isPlaying = true
	v.playBtn.SetIconName("media-playback-pause-symbolic")
	v.stageStack.SetVisibleChildName("video")

	if subtitlePath != "" {
		v.LoadSubtitleFile(subtitlePath, false)
	} else {
		dir := filepath.Dir(uriOrPath)
		stem := strings.TrimSuffix(filepath.Base(uriOrPath), filepath.Ext(uriOrPath))
		if entries, err := os.ReadDir(dir); err == nil {
			for _, e := range entries {
				if e.IsDir() || strings.HasPrefix(e.Name(), ".") {
					continue
				}
				if state.MatchesSubtitleStem(stem, e.Name()) {
					v.LoadSubtitleFile(filepath.Join(dir, e.Name()), false)
					break
				}
			}
		}
	}

	v.recordInitialHistory(seekSec)
	v.renderOnce(true)
	v.app.MPRIS.UpdateState("Playing", title, "Scena Cinema", seekSec, 0, v.volScale.GetValue()/100.0)
	v.app.SNI.SetStatusText("Playing · " + title)
}

// canonicalLocalPath decodes file:// URIs into filesystem paths (single decode via url.Parse so %2520 stays %20).
func canonicalLocalPath(raw string) (localPath string, isLocal bool) {
	if strings.HasPrefix(strings.ToLower(raw), "file://") {
		if u, err := url.Parse(raw); err == nil && u.Path != "" {
			return u.Path, true
		}
	}
	if strings.HasPrefix(strings.ToLower(raw), "http://") || strings.HasPrefix(strings.ToLower(raw), "https://") {
		return "", false
	}
	return raw, true
}

func (v *CinemaView) recordInitialHistory(posSec float64) {
	if v.activeURI == "" || v.app.History == nil {
		return
	}
	sub := state.Tr("history.localSource", "Local")
	kind := "local"
	var entryID string
	resumeTarget := v.activeURI
	if localPath, ok := canonicalLocalPath(v.activeURI); ok {
		resumeTarget = localPath
		entryID = v.app.History.CanonicalID("local", localPath, "", "", "")
	} else {
		sub = state.Tr("history.urlSource", "Stream")
		kind = "url"
		entryID = v.app.History.CanonicalID("url", "", v.activeURI, "", "")
	}
	v.activeEntryID = entryID
	var posPtr *float64
	if posSec > 0 {
		p := posSec
		posPtr = &p
	}
	_ = v.app.History.Record(coreabi.WatchHistoryEntry{
		ID:              entryID,
		SourcePluginID:  "com.scenaplayer.plugin.library",
		SourceKind:      kind,
		Title:           v.activeTitle,
		Subtitle:        &sub,
		ResumeTarget:    resumeTarget,
		PositionSeconds: posPtr,
	})
}

func (v *CinemaView) LoadSubtitleFile(path string, notify bool) {
	if v.app.Kernel == nil {
		v.mw.ShowToast("Rust core unavailable — cannot parse subtitle")
		return
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		v.mw.ShowToast("Subtitle read failed: " + err.Error())
		return
	}
	ext := strings.TrimPrefix(strings.ToLower(filepath.Ext(path)), ".")
	cues, err := v.app.Kernel.ParseSubtitleBytes(raw, ext)
	if err != nil {
		v.mw.ShowToast("Subtitle parse error: " + err.Error())
		return
	}
	v.cues = cues
	if notify {
		v.mw.ShowToast(fmt.Sprintf("Loaded %d subtitle cue(s)", len(cues)))
	}
}

func (v *CinemaView) PromptSubtitleFile() {
	dlg := gtk.NewFileDialog()
	dlg.SetTitle("Select Subtitle File")
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := dlg.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil {
			return
		}
		if p := f.GetPath(); p != "" {
			v.LoadSubtitleFile(p, true)
		}
	})
	dlg.Open(&v.mw.Win.Window, nil, cb, token)
}

func (v *CinemaView) TogglePlayPause() {
	if v.player == nil {
		return
	}
	paused := v.player.TogglePause()
	v.isPlaying = !paused
	snap := v.player.Snapshot()
	if paused {
		v.playBtn.SetIconName("media-playback-start-symbolic")
		v.app.MPRIS.UpdateState("Paused", v.activeTitle, "Scena Cinema", snap.Position, snap.Duration, v.volScale.GetValue()/100.0)
		v.app.SNI.SetStatusText("Paused · " + v.activeTitle)
	} else {
		v.playBtn.SetIconName("media-playback-pause-symbolic")
		v.app.MPRIS.UpdateState("Playing", v.activeTitle, "Scena Cinema", snap.Position, snap.Duration, v.volScale.GetValue()/100.0)
		v.app.SNI.SetStatusText("Playing · " + v.activeTitle)
	}
}

func (v *CinemaView) SetPaused(paused bool) {
	if v.player == nil {
		return
	}
	v.player.SetPaused(paused)
	v.isPlaying = !paused
	if paused {
		v.playBtn.SetIconName("media-playback-start-symbolic")
	} else {
		v.playBtn.SetIconName("media-playback-pause-symbolic")
	}
}

func (v *CinemaView) PauseForOtherStage() {
	if v.player != nil && v.isPlaying {
		v.SetPaused(true)
	}
}

func (v *CinemaView) Stop() {
	if v.player != nil {
		v.player.Stop()
	}
	v.isPlaying = false
	v.activeEntryID = ""
	v.playBtn.SetIconName("media-playback-start-symbolic")
	v.subLabel.SetVisible(false)
	v.stageStack.SetVisibleChildName("empty")
	v.app.MPRIS.UpdateState("Stopped", "", "", 0, 0, v.volScale.GetValue()/100.0)
	v.app.SNI.SetStatusText("Media Theater")
}

func (v *CinemaView) SeekRelative(delta float64) {
	if v.player != nil {
		v.player.SeekRelative(delta)
	}
}

func (v *CinemaView) SetSpeed(speed float64) {
	if v.player != nil {
		v.player.SetSpeed(speed)
	}
	if v.speedDrop != nil {
		vals := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
		v.speedDrop.SetSelected(speedIndex(speed, vals))
	}
	if !v.suppressPersist {
		_ = v.app.Prefs.Update(func(p *models.Preferences) { p.PlaybackSpeed = speed })
	}
}

func (v *CinemaView) SetLoop(loop bool) {
	if v.player != nil {
		v.player.SetLoop(loop)
	}
	if v.loopBtn != nil && v.loopBtn.GetActive() != loop {
		v.loopBtn.SetActive(loop)
	}
	if !v.suppressPersist {
		_ = v.app.Prefs.Update(func(p *models.Preferences) { p.LoopEnabled = loop })
	}
}

func (v *CinemaView) tick() {
	if v.player == nil {
		return
	}
	if ev := v.player.PollEvents(); ev.ErrorMsg != "" {
		v.isPlaying = false
		v.playBtn.SetIconName("media-playback-start-symbolic")
		v.stageStack.SetVisibleChildName("empty")
		v.mw.ShowToast("Playback failed: " + ev.ErrorMsg)
		v.app.MPRIS.UpdateState("Stopped", "", "", 0, 0, v.volScale.GetValue()/100.0)
		return
	} else if ev.EOF {
		if v.activeEntryID != "" {
			snap := v.player.Snapshot()
			_ = v.app.History.UpdateProgress(v.activeEntryID, snap.Duration, snap.Duration, true)
		}
		if v.app.Prefs.Snapshot().AutoNextEpisode && len(v.queue) > 0 && v.queueIdx+1 < len(v.queue) {
			v.NextTrackInQueue()
			return
		}
	}
	snap := v.player.Snapshot()
	if !snap.Loaded {
		return
	}
	v.renderOnce(false)

	// Guard seek slider against fighting active drags or recent user seeks (P1-10).
	if !v.isSeeking && time.Since(v.lastUserSeekAt) > 400*time.Millisecond {
		v.ignoreSeek = true
		if snap.Duration > 0 {
			v.seekScale.SetRange(0, snap.Duration)
			v.seekScale.SetValue(snap.Position)
		}
		v.ignoreSeek = false
	}
	v.timeLabel.SetText(fmt.Sprintf("%s / %s", formatClock(snap.Position), formatClock(snap.Duration)))

	status := "Playing"
	if snap.Paused {
		status = "Paused"
	}
	if math.Abs(snap.Position-v.lastHistorySec) >= 5 || v.lastHistorySec < 0 {
		v.lastHistorySec = snap.Position
		completed := snap.Duration > 0 && snap.Position >= snap.Duration*0.95
		_ = v.app.History.UpdateProgress(v.activeEntryID, snap.Position, snap.Duration, completed)
		v.app.MPRIS.UpdateState(status, v.activeTitle, "Scena Cinema", snap.Position, snap.Duration, snap.Volume/100.0)
	}

	// Render stacked overlapping bilingual subtitle cues (P2).
	if len(v.cues) > 0 {
		active := ActiveSubtitleText(v.cues, snap.Position)
		if active != "" {
			v.subLabel.SetText(active)
			v.subLabel.SetVisible(true)
		} else {
			v.subLabel.SetVisible(false)
		}
	}
}

func (v *CinemaView) renderOnce(force bool) {
	if v.player == nil {
		return
	}
	rgba, w, h, stride, ok := v.player.RenderFrame(force)
	if !ok || len(rgba) == 0 || w <= 0 || h <= 0 {
		return
	}
	bytes := glib.NewBytes(rgba, uint(len(rgba)))
	tex := gdk.NewMemoryTexture(int32(w), int32(h), gdk.MemoryR8g8b8a8Value, bytes, uint(stride))
	v.picture.SetPaintable(tex)
	tex.Unref()
	bytes.Unref()
}

func (v *CinemaView) Close() {
	if v.timerID != 0 {
		glib.SourceRemove(v.timerID)
		v.timerID = 0
	}
	if v.player != nil {
		v.player.Close()
		v.player = nil
	}
}

func formatClock(sec float64) string {
	if sec < 0 {
		sec = 0
	}
	total := int(sec)
	m := total / 60
	s := total % 60
	h := m / 60
	if h > 0 {
		return fmt.Sprintf("%d:%02d:%02d", h, m%60, s)
	}
	return fmt.Sprintf("%02d:%02d", m, s)
}
