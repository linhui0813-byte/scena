package ui

import (
	"fmt"
	"math"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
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
	surface         *VideoSurface
	subLabel        *gtk.Label
	sub2Label       *gtk.Label
	titleLabel      *gtk.Label
	timeLabel       *gtk.Label
	seekScale       *gtk.Scale
	prevBtn         *gtk.Button
	playBtn         *gtk.Button
	nextBtn         *gtk.Button
	muteBtn         *gtk.ToggleButton
	loopBtn         *gtk.ToggleButton
	speedDrop       *gtk.DropDown
	audioDrop       *gtk.DropDown
	subDrop         *gtk.DropDown
	sleepDrop       *gtk.DropDown
	volScale        *gtk.Scale
	stageStack      *gtk.Stack
	cues            []coreabi.SubtitleCue
	cues2           []coreabi.SubtitleCue
	audioTrackIDs   []int64
	subTrackIDs     []int64
	trackCountSeen  int64
	suppressTracks  bool
	activeTitle     string
	activeURI       string
	activeEntryID   string
	activeArtwork   string
	queue           []string
	queueIdx        int
	timerID         uint32
	ignoreSeek      bool
	suppressPersist bool
	isSeeking       bool
	lastUserSeekAt  time.Time
	isPlaying       bool
	lastHistorySec  float64
	abLoopA         float64
	abLoopB         float64
	sleepDeadline   time.Time
	sleepEndOfTrack bool
	miniWin         *adw.Window
	miniTitleLbl    *gtk.Label
	miniPlayBtn     *gtk.Button
	onMiniPlay      func(gtk.Button)
	onMiniPrev      func(gtk.Button)
	onMiniNext      func(gtk.Button)
	onMiniExpand    func(gtk.Button)
	onMiniOpen      func(gtk.Button)

	speedNotify   notifySlot
	audioNotify   notifySlot
	subNotify     notifySlot
	sleepNotify   notifySlot
	onTick        glib.SourceFunc
	onPrev        func(gtk.Button)
	onPlay        func(gtk.Button)
	onNext        func(gtk.Button)
	onBack10      func(gtk.Button)
	onFwd10       func(gtk.Button)
	onMute        func(gtk.ToggleButton)
	onFull        func(gtk.Button)
	onOpenFile    func(gtk.Button)
	onLoadSub     func(gtk.Button)
	onLoadSub2    func(gtk.Button)
	onSubOffMinus func(gtk.Button)
	onSubOffPlus  func(gtk.Button)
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
		app:     app,
		mw:      mw,
		abLoopA: -1,
		abLoopB: -1,
	}

	if p, err := mpv.NewCore(960, 540); err != nil {
		v.playerErr = err.Error()
	} else {
		v.player = p
		snap := app.Prefs.Snapshot()
		p.SetVolume(snap.Volume * 100.0)
		p.SetSpeed(snap.PlaybackSpeed)
		p.SetLoop(snap.LoopEnabled)
		v.ApplyAudioDSP()
	}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	// Inline header bar wrapped cleanly so narrow windows never clip controls.
	infoScroll := gtk.NewScrolledWindow()
	infoScroll.SetPolicy(gtk.PolicyAutomaticValue, gtk.PolicyNeverValue)
	infoScroll.SetPropagateNaturalWidth(false)
	infoBar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	infoBar.AddCssClass("scena-toolbar-strip")
	titleLbl := gtk.NewLabel(state.Tr("cinema.stageReady", "Cinema Stage Ready"))
	titleLbl.SetXalign(0)
	titleLbl.SetEllipsize(pango.EllipsizeEndValue)
	titleLbl.SetHexpand(true)
	titleLbl.AddCssClass("heading")
	v.titleLabel = titleLbl
	infoBar.Append(&titleLbl.Widget)

	openBtn := gtk.NewButtonFromIconName("document-open-symbolic")
	openBtn.SetTooltipText(state.Tr("action.openFile", "Open video or audio file"))
	setA11yLabel(openBtn, state.Tr("action.openFile", "Open video or audio file"))
	v.onOpenFile = func(_ gtk.Button) { mw.PromptOpenMediaFile() }
	openBtn.ConnectClicked(&v.onOpenFile)
	infoBar.Append(&openBtn.Widget)

	subBtn := gtk.NewButtonFromIconName("media-view-subtitles-symbolic")
	subBtn.SetTooltipText(state.Tr("cinema.loadPrimarySubtitle", "Load primary subtitle"))
	setA11yLabel(subBtn, state.Tr("cinema.loadPrimarySubtitle", "Load primary subtitle"))
	v.onLoadSub = func(_ gtk.Button) { v.PromptSubtitleFile(false) }
	subBtn.ConnectClicked(&v.onLoadSub)
	infoBar.Append(&subBtn.Widget)

	sub2Btn := gtk.NewButtonWithLabel(state.Tr("cinema.subSlot2", "Sub 2"))
	sub2Btn.AddCssClass("flat")
	sub2Btn.SetTooltipText(state.Tr("cinema.loadSecondarySubtitle", "Load secondary subtitle"))
	setA11yLabel(sub2Btn, state.Tr("cinema.loadSecondarySubtitle", "Load secondary subtitle"))
	v.onLoadSub2 = func(_ gtk.Button) { v.PromptSubtitleFile(true) }
	sub2Btn.ConnectClicked(&v.onLoadSub2)
	infoBar.Append(&sub2Btn.Widget)

	subOffMinus := gtk.NewButtonWithLabel("−0.5s")
	subOffMinus.AddCssClass("flat")
	setA11yLabel(subOffMinus, "Decrease subtitle delay")
	v.onSubOffMinus = func(_ gtk.Button) { v.adjustSubtitleOffset(-0.5) }
	subOffMinus.ConnectClicked(&v.onSubOffMinus)
	infoBar.Append(&subOffMinus.Widget)

	subOffPlus := gtk.NewButtonWithLabel("+0.5s")
	subOffPlus.AddCssClass("flat")
	setA11yLabel(subOffPlus, "Increase subtitle delay")
	v.onSubOffPlus = func(_ gtk.Button) { v.adjustSubtitleOffset(0.5) }
	subOffPlus.ConnectClicked(&v.onSubOffPlus)
	infoBar.Append(&subOffPlus.Widget)

	miniBtn := gtk.NewButtonFromIconName("pip-in-symbolic")
	miniBtn.AddCssClass("flat")
	miniBtn.SetTooltipText(state.Tr("nav.miniPlayer", "Mini-Player"))
	setA11yLabel(miniBtn, state.Tr("nav.miniPlayer", "Mini-Player"))
	v.onMiniOpen = func(_ gtk.Button) { v.ShowMiniPlayer() }
	miniBtn.ConnectClicked(&v.onMiniOpen)
	infoScroll.SetChild(&infoBar.Widget)
	root.Append(&infoScroll.Widget)

	// Video stage overlay: GtkGLArea (GPU OpenGL) + fallback GtkPicture (SW) + dual subtitle overlays.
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

	surface := NewVideoSurface(v.player)
	v.surface = surface
	dbl := gtk.NewGestureClick()
	dbl.SetButton(1)
	v.onDblClick = func(_ gtk.GestureClick, nPress int32, _ float64, _ float64) {
		if nPress == 2 {
			v.toggleFullscreen()
		}
	}
	dbl.ConnectPressed(&v.onDblClick)
	surface.Stack.AddController(&dbl.EventController)
	overlay.SetChild(&surface.Stack.Widget)

	sub2Lbl := gtk.NewLabel("")
	sub2Lbl.AddCssClass("scena-subtitle-overlay")
	sub2Lbl.SetHalign(gtk.AlignCenterValue)
	sub2Lbl.SetValign(gtk.AlignStartValue)
	sub2Lbl.SetJustify(gtk.JustifyCenterValue)
	sub2Lbl.SetWrap(true)
	sub2Lbl.SetMarginTop(SpaceLG)
	sub2Lbl.SetVisible(false)
	v.sub2Label = sub2Lbl
	overlay.AddOverlay(&sub2Lbl.Widget)

	subLbl := gtk.NewLabel("")
	subLbl.AddCssClass("scena-subtitle-overlay")
	subLbl.SetHalign(gtk.AlignCenterValue)
	subLbl.SetValign(gtk.AlignEndValue)
	subLbl.SetJustify(gtk.JustifyCenterValue)
	subLbl.SetWrap(true)
	subLbl.SetVisible(false)
	v.subLabel = subLbl
	overlay.AddOverlay(&subLbl.Widget)
	v.ApplySubtitleStyle()

	emptyBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	emptyBox.SetValign(gtk.AlignCenterValue)
	emptyBox.SetHalign(gtk.AlignCenterValue)
	emptyIcon := gtk.NewImageFromIconName("media-playback-start-symbolic")
	emptyIcon.SetPixelSize(48)
	emptyTitle := gtk.NewLabel(state.Tr("cinema.stageReady", "Cinema Stage Ready"))
	emptyTitle.AddCssClass("title-2")
	emptyDesc := gtk.NewLabel(state.Tr("cinema.fullscreenHint", "Open a file or pick media from Local Media / Podcasts. Space plays/pauses; ←/→ seeks; M mutes; [/] speed."))
	emptyDesc.AddCssClass("dim-label")
	emptyDesc.SetWrap(true)
	emptyDesc.SetJustify(gtk.JustifyCenterValue)
	emptyDesc.SetMaxWidthChars(50)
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
	setA11yLabel(seek, state.Tr("a11y.playbackSeekBar", "Playback seek bar"))
	v.seekScale = seek

	seekClick := gtk.NewGestureClick()
	seekClick.SetButton(1)
	v.onSeekPressed = func(_ gtk.GestureClick, _ int32, _ float64, _ float64) { v.isSeeking = true }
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

	ctrlScroll := gtk.NewScrolledWindow()
	ctrlScroll.SetPolicy(gtk.PolicyAutomaticValue, gtk.PolicyNeverValue)
	ctrlScroll.SetPropagateNaturalWidth(false)
	ctrlRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)

	prevBtn := gtk.NewButtonFromIconName("media-skip-backward-symbolic")
	prevBtn.SetTooltipText(state.Tr("a11y.previousItem", "Previous item"))
	setA11yLabel(prevBtn, state.Tr("a11y.previousItem", "Previous item"))
	prevBtn.SetSensitive(false)
	v.prevBtn = prevBtn
	v.onPrev = func(_ gtk.Button) { v.PrevTrackInQueue() }
	prevBtn.ConnectClicked(&v.onPrev)

	backBtn := gtk.NewButtonFromIconName("media-seek-backward-symbolic")
	backBtn.SetTooltipText(state.Tr("action.skipBack", "Skip back 10 seconds"))
	setA11yLabel(backBtn, state.Tr("action.skipBack", "Skip back 10 seconds"))
	v.onBack10 = func(_ gtk.Button) { v.SeekRelative(-10) }
	backBtn.ConnectClicked(&v.onBack10)

	playBtn := gtk.NewButtonFromIconName("media-playback-start-symbolic")
	playBtn.SetTooltipText(state.Tr("action.play", "Play / Pause (Space)"))
	setA11yLabel(playBtn, state.Tr("action.play", "Play / Pause"))
	playBtn.AddCssClass("suggested-action")
	v.playBtn = playBtn
	v.onPlay = func(_ gtk.Button) { v.TogglePlayPause() }
	playBtn.ConnectClicked(&v.onPlay)

	fwdBtn := gtk.NewButtonFromIconName("media-seek-forward-symbolic")
	fwdBtn.SetTooltipText(state.Tr("action.skipForward", "Skip forward 10 seconds"))
	setA11yLabel(fwdBtn, state.Tr("action.skipForward", "Skip forward 10 seconds"))
	v.onFwd10 = func(_ gtk.Button) { v.SeekRelative(10) }
	fwdBtn.ConnectClicked(&v.onFwd10)

	nextBtn := gtk.NewButtonFromIconName("media-skip-forward-symbolic")
	nextBtn.SetTooltipText(state.Tr("a11y.nextItem", "Next item"))
	setA11yLabel(nextBtn, state.Tr("a11y.nextItem", "Next item"))
	nextBtn.SetSensitive(false)
	v.nextBtn = nextBtn
	v.onNext = func(_ gtk.Button) { v.NextTrackInQueue() }
	nextBtn.ConnectClicked(&v.onNext)

	loopBtn := gtk.NewToggleButton()
	loopBtn.SetIconName("media-playlist-repeat-symbolic")
	loopBtn.SetTooltipText(state.Tr("action.loop", "Loop active media"))
	setA11yLabel(loopBtn, state.Tr("action.loop", "Loop active media"))
	v.suppressPersist = true
	loopBtn.SetActive(app.Prefs.Snapshot().LoopEnabled)
	v.loopBtn = loopBtn
	v.onLoop = func(b gtk.ToggleButton) { v.SetLoop(b.GetActive()) }
	loopBtn.ConnectToggled(&v.onLoop)

	speedVals := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
	speedDrop := gtk.NewDropDown(gtk.NewStringList([]string{"0.75x", "1.0x", "1.25x", "1.5x", "2.0x"}), nil)
	speedDrop.SetSelected(speedIndex(app.Prefs.Snapshot().PlaybackSpeed, speedVals))
	speedDrop.SetTooltipText(state.Tr("settings.defaults", "Playback speed"))
	setA11yLabel(speedDrop, "Playback speed")
	v.speedNotify.watchUint(&speedDrop.Object, speedDrop.GetSelected, func(sel uint32) {
		if int(sel) >= 0 && int(sel) < len(speedVals) {
			v.SetSpeed(speedVals[sel])
		}
	})
	v.speedDrop = speedDrop

	// Embedded audio & subtitle track pickers populated from libmpv.
	audioDrop := gtk.NewDropDown(gtk.NewStringList([]string{state.Tr("audio.none", "Audio: Auto")}), nil)
	audioDrop.SetTooltipText(state.Tr("a11y.audioTrack", "Audio track"))
	setA11yLabel(audioDrop, state.Tr("a11y.audioTrack", "Audio track"))
	v.audioNotify.watchUint(&audioDrop.Object, audioDrop.GetSelected, func(sel uint32) {
		if v.suppressTracks || v.player == nil || int(sel) >= len(v.audioTrackIDs) {
			return
		}
		v.player.SetAudioTrack(v.audioTrackIDs[sel])
	})
	v.audioDrop = audioDrop

	subDrop := gtk.NewDropDown(gtk.NewStringList([]string{state.Tr("subtitle.off", "Subs: Off")}), nil)
	subDrop.SetTooltipText(state.Tr("a11y.primarySubtitleTrack", "Subtitle track"))
	setA11yLabel(subDrop, state.Tr("a11y.primarySubtitleTrack", "Subtitle track"))
	v.subNotify.watchUint(&subDrop.Object, subDrop.GetSelected, func(sel uint32) {
		if v.suppressTracks || v.player == nil || int(sel) >= len(v.subTrackIDs) {
			return
		}
		v.player.SetSubtitleTrack(v.subTrackIDs[sel])
	})
	v.subDrop = subDrop

	sleepDrop := gtk.NewDropDown(gtk.NewStringList([]string{
		state.Tr("sleepTimer.off", "Timer: Off"),
		"15m", "30m", "60m",
		state.Tr("sleepTimer.endOfTrack", "End of Track"),
	}), nil)
	sleepDrop.SetTooltipText(state.Tr("sleepTimer.sectionTitle", "Sleep Timer"))
	setA11yLabel(sleepDrop, state.Tr("sleepTimer.sectionTitle", "Sleep Timer"))
	v.sleepNotify.watchUint(&sleepDrop.Object, sleepDrop.GetSelected, func(sel uint32) {
		v.sleepEndOfTrack = false
		v.sleepDeadline = time.Time{}
		switch sel {
		case 1:
			v.sleepDeadline = time.Now().Add(15 * time.Minute)
		case 2:
			v.sleepDeadline = time.Now().Add(30 * time.Minute)
		case 3:
			v.sleepDeadline = time.Now().Add(60 * time.Minute)
		case 4:
			v.sleepEndOfTrack = true
		}
	})
	v.sleepDrop = sleepDrop
	infoBar.Append(&audioDrop.Widget)
	infoBar.Append(&subDrop.Widget)
	infoBar.Append(&sleepDrop.Widget)
	infoBar.Append(&miniBtn.Widget)

	muteBtn := gtk.NewToggleButton()
	muteBtn.SetIconName("audio-volume-medium-symbolic")
	muteBtn.SetTooltipText(state.Tr("a11y.toggleMute", "Mute / Unmute (M)"))
	setA11yLabel(muteBtn, state.Tr("a11y.toggleMute", "Mute"))
	v.muteBtn = muteBtn
	v.onMute = func(b gtk.ToggleButton) {
		muted := b.GetActive()
		if v.player != nil {
			v.player.SetMute(muted)
		}
		if muted {
			b.SetIconName("audio-volume-muted-symbolic")
		} else {
			b.SetIconName("audio-volume-medium-symbolic")
		}
	}
	muteBtn.ConnectToggled(&v.onMute)

	volScale := gtk.NewScaleWithRange(gtk.OrientationHorizontalValue, 0, 150, 1)
	volScale.SetDrawValue(false)
	volScale.SetSizeRequest(56, -1)
	volScale.SetValue(app.Prefs.Snapshot().Volume * 100.0)
	setA11yLabel(volScale, state.Tr("settings.volume", "Volume"))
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
	fullBtn.SetTooltipText(state.Tr("a11y.toggleFullscreen", "Toggle fullscreen (F)"))
	setA11yLabel(fullBtn, state.Tr("a11y.toggleFullscreen", "Toggle fullscreen"))
	v.onFull = func(_ gtk.Button) { v.toggleFullscreen() }
	fullBtn.ConnectClicked(&v.onFull)

	spacer := gtk.NewBox(gtk.OrientationHorizontalValue, 0)
	spacer.SetHexpand(true)

	ctrlRow.Append(&prevBtn.Widget)
	ctrlRow.Append(&backBtn.Widget)
	ctrlRow.Append(&playBtn.Widget)
	ctrlRow.Append(&fwdBtn.Widget)
	ctrlRow.Append(&nextBtn.Widget)
	ctrlRow.Append(&loopBtn.Widget)
	ctrlRow.Append(&speedDrop.Widget)
	ctrlRow.Append(&spacer.Widget)
	ctrlRow.Append(&muteBtn.Widget)
	ctrlRow.Append(&volScale.Widget)
	ctrlRow.Append(&fullBtn.Widget)
	ctrlScroll.SetChild(&ctrlRow.Widget)
	transport.Append(&ctrlScroll.Widget)
	root.Append(&transport.Widget)

	v.onTick = func(_ uintptr) bool {
		v.tick()
		return true
	}
	v.timerID = glib.TimeoutAdd(33, &v.onTick, 0)
	return v
}

func (v *CinemaView) toggleFullscreen() {
	if v.mw.Win.IsFullscreen() {
		v.mw.Win.Unfullscreen()
	} else {
		v.mw.Win.Fullscreen()
	}
}

// HandleKey wires Cinema playback keyboard shortcuts cleanly.
func (v *CinemaView) HandleKey(keyval uint32, mods gdk.ModifierType) bool {
	shift := (mods & gdk.ShiftMaskValue) != 0
	switch keyval {
	case uint32(gdk.KEY_space):
		v.TogglePlayPause()
		return true
	case uint32(gdk.KEY_Left):
		if shift {
			v.SeekRelative(-30)
		} else {
			v.SeekRelative(-10)
		}
		return true
	case uint32(gdk.KEY_Right):
		if shift {
			v.SeekRelative(30)
		} else {
			v.SeekRelative(10)
		}
		return true
	case '[', '{':
		if v.player != nil {
			v.SetSpeed(math.Max(0.25, v.player.Snapshot().Speed-0.25))
		}
		return true
	case ']', '}':
		if v.player != nil {
			v.SetSpeed(math.Min(4.0, v.player.Snapshot().Speed+0.25))
		}
		return true
	case 'm', 'M':
		v.muteBtn.SetActive(!v.muteBtn.GetActive())
		return true
	case 'a', 'A':
		if v.player != nil {
			v.abLoopA = v.player.Snapshot().Position
			v.player.SetABLoop(v.abLoopA, v.abLoopB)
			v.mw.ShowToast(fmt.Sprintf("%s: %s", state.Tr("abLoop.setA", "Loop A"), formatClock(v.abLoopA)))
		}
		return true
	case 'b', 'B':
		if v.player != nil {
			pos := v.player.Snapshot().Position
			if v.abLoopA >= 0 && pos <= v.abLoopA+0.5 {
				v.mw.ShowToast(state.Tr("abLoop.tooShort", "Loop range too short"))
			} else {
				v.abLoopB = pos
				v.player.SetABLoop(v.abLoopA, v.abLoopB)
				v.mw.ShowToast(fmt.Sprintf("%s: %s", state.Tr("abLoop.setB", "Loop B"), formatClock(v.abLoopB)))
			}
		}
		return true
	case '\\':
		v.abLoopA, v.abLoopB = -1, -1
		if v.player != nil {
			v.player.SetABLoop(-1, -1)
		}
		v.mw.ShowToast(state.Tr("abLoop.clear", "A-B loop cleared"))
		return true
	case 'f', 'F':
		v.toggleFullscreen()
		return true
	case uint32(gdk.KEY_Escape):
		if v.mw.Win.IsFullscreen() {
			v.mw.Win.Unfullscreen()
			return true
		}
	}
	return false
}

func (v *CinemaView) ApplyAudioDSP() {
	if v.player == nil {
		return
	}
	snap := v.app.Prefs.Snapshot()
	if !snap.AudioEQEnabled || snap.AudioEQPreset == "" || snap.AudioEQPreset == "flat" {
		v.player.SetAudioFilter("")
		return
	}
	var af string
	switch snap.AudioEQPreset {
	case "dialogue":
		af = "lavfi=[equalizer=f=1000:t=q:w=1.2:g=4,equalizer=f=2500:t=q:w=1.2:g=5,equalizer=f=120:t=q:w=1:g=-3]"
	case "cinema":
		af = "lavfi=[equalizer=f=60:t=q:w=1:g=4,equalizer=f=2000:t=q:w=1.5:g=2,equalizer=f=10000:t=q:w=1:g=3]"
	case "music":
		af = "lavfi=[equalizer=f=80:t=q:w=1:g=3,equalizer=f=4000:t=q:w=1.5:g=2,equalizer=f=12000:t=q:w=1:g=3]"
	case "bassBoost":
		af = "lavfi=[equalizer=f=64:t=q:w=1:g=6,equalizer=f=125:t=q:w=1:g=4]"
	case "trebleLift":
		af = "lavfi=[equalizer=f=4000:t=q:w=1:g=4,equalizer=f=8000:t=q:w=1:g=5]"
	case "lateNight":
		af = "lavfi=[acompressor=threshold=-20dB:ratio=4:attack=5:release=100]"
	}
	v.player.SetAudioFilter(af)
}

func (v *CinemaView) ApplySubtitleStyle() {
	if v.subLabel == nil {
		return
	}
	scale := v.app.Prefs.Snapshot().SubtitleFontScale
	classes := []string{"scena-sub-sm", "scena-sub-md", "scena-sub-lg", "scena-sub-xl"}
	for _, cls := range classes {
		v.subLabel.RemoveCssClass(cls)
		if v.sub2Label != nil {
			v.sub2Label.RemoveCssClass(cls)
		}
	}
	cls := "scena-sub-md"
	switch {
	case scale > 0 && scale <= 0.9:
		cls = "scena-sub-sm"
	case scale >= 1.35:
		cls = "scena-sub-xl"
	case scale >= 1.15:
		cls = "scena-sub-lg"
	}
	v.subLabel.AddCssClass(cls)
	if v.sub2Label != nil {
		v.sub2Label.AddCssClass(cls)
	}
}

func (v *CinemaView) adjustSubtitleOffset(delta float64) {
	_ = v.app.Prefs.Update(func(p *models.Preferences) { p.SubtitleOffsetSec += delta })
	cur := v.app.Prefs.Snapshot().SubtitleOffsetSec
	v.mw.ShowToast(fmt.Sprintf("Subtitle offset: %+.1fs", cur))
}

func (v *CinemaView) ShowMiniPlayer() {
	if v.miniWin == nil {
		win := adw.NewWindow()
		win.SetTitle(state.Tr("nav.miniPlayer", "Mini-Player"))
		win.SetDefaultSize(380, 120)
		win.SetTransientFor(&v.mw.Win.Window)
		win.SetHideOnClose(true)
		tv := adw.NewToolbarView()
		hb := adw.NewHeaderBar()
		tv.AddTopBar(&hb.Widget)

		box := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
		box.SetMarginTop(SpaceSM)
		box.SetMarginBottom(SpaceSM)
		box.SetMarginStart(SpaceMD)
		box.SetMarginEnd(SpaceMD)

		tLbl := gtk.NewLabel(v.activeTitle)
		tLbl.SetEllipsize(pango.EllipsizeEndValue)
		tLbl.AddCssClass("heading")
		v.miniTitleLbl = tLbl

		row := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
		row.SetHalign(gtk.AlignCenterValue)
		pBtn := gtk.NewButtonFromIconName("media-skip-backward-symbolic")
		pBtn.SetTooltipText(state.Tr("a11y.previousItem", "Previous"))
		setA11yLabel(pBtn, state.Tr("a11y.previousItem", "Previous"))
		v.onMiniPrev = func(_ gtk.Button) { v.PrevTrackInQueue() }
		pBtn.ConnectClicked(&v.onMiniPrev)

		plBtn := gtk.NewButtonFromIconName("media-playback-start-symbolic")
		plBtn.AddCssClass("suggested-action")
		plBtn.SetTooltipText(state.Tr("action.play", "Play / Pause"))
		setA11yLabel(plBtn, state.Tr("action.play", "Play / Pause"))
		v.miniPlayBtn = plBtn
		v.onMiniPlay = func(_ gtk.Button) { v.TogglePlayPause() }
		plBtn.ConnectClicked(&v.onMiniPlay)

		nBtn := gtk.NewButtonFromIconName("media-skip-forward-symbolic")
		nBtn.SetTooltipText(state.Tr("a11y.nextItem", "Next"))
		setA11yLabel(nBtn, state.Tr("a11y.nextItem", "Next"))
		v.onMiniNext = func(_ gtk.Button) { v.NextTrackInQueue() }
		nBtn.ConnectClicked(&v.onMiniNext)

		expBtn := gtk.NewButtonFromIconName("view-fullscreen-symbolic")
		expBtn.SetTooltipText(state.Tr("action.expandToCinema", "Open in Main Window"))
		setA11yLabel(expBtn, state.Tr("action.expandToCinema", "Open in Main Window"))
		v.onMiniExpand = func(_ gtk.Button) {
			win.SetVisible(false)
			v.mw.Win.Present()
			v.mw.Navigate(models.Route{Kind: "cinema"})
		}
		expBtn.ConnectClicked(&v.onMiniExpand)

		row.Append(&pBtn.Widget)
		row.Append(&plBtn.Widget)
		row.Append(&nBtn.Widget)
		row.Append(&expBtn.Widget)
		box.Append(&tLbl.Widget)
		box.Append(&row.Widget)
		tv.SetContent(&box.Widget)
		win.SetContent(&tv.Widget)
		v.miniWin = win
	}
	v.syncMiniPlayer()
	v.miniWin.Present()
}

func (v *CinemaView) syncMiniPlayer() {
	if v.miniTitleLbl != nil {
		title := v.activeTitle
		if title == "" {
			title = state.Tr("cinema.stageReady", "No active media")
		}
		v.miniTitleLbl.SetText(title)
	}
	if v.miniPlayBtn != nil {
		if v.isPlaying {
			v.miniPlayBtn.SetIconName("media-playback-pause-symbolic")
		} else {
			v.miniPlayBtn.SetIconName("media-playback-start-symbolic")
		}
	}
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
	v.updateQueueNavState()
}

func (v *CinemaView) updateQueueNavState() {
	canPrev := len(v.queue) > 0 && v.queueIdx > 0
	canNext := len(v.queue) > 0 && v.queueIdx+1 < len(v.queue)
	if v.prevBtn != nil {
		v.prevBtn.SetSensitive(canPrev)
	}
	if v.nextBtn != nil {
		v.nextBtn.SetSensitive(canNext)
	}
	if v.app.MPRIS != nil {
		v.app.MPRIS.SetQueueCapabilities(canNext, canPrev)
	}
}

func (v *CinemaView) NextTrackInQueue() {
	if len(v.queue) == 0 || v.queueIdx+1 >= len(v.queue) {
		return
	}
	v.queueIdx++
	v.updateQueueNavState()
	v.OpenMedia(v.queue[v.queueIdx], "", "", 0)
}

func (v *CinemaView) PrevTrackInQueue() {
	if len(v.queue) == 0 || v.queueIdx <= 0 {
		return
	}
	v.queueIdx--
	v.updateQueueNavState()
	v.OpenMedia(v.queue[v.queueIdx], "", "", 0)
}

func (v *CinemaView) SetVolumePercent(pct float64) {
	pct = math.Max(0, math.Min(150, pct))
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
	v.OpenMediaWithArtwork(uriOrPath, title, subtitlePath, "", seekSec)
}

func (v *CinemaView) OpenMediaWithArtwork(uriOrPath, title, subtitlePath, artworkPath string, seekSec float64) {
	if v.player == nil {
		v.mw.ShowToast("libmpv unavailable: " + v.playerErr)
		return
	}
	if title == "" {
		title = filepath.Base(uriOrPath)
	}
	v.activeTitle = title
	v.activeURI = uriOrPath
	v.activeArtwork = artworkPath
	v.lastHistorySec = -1
	v.trackCountSeen = -1
	v.titleLabel.SetText(title)
	v.cues = nil
	v.cues2 = nil
	v.subLabel.SetVisible(false)
	v.sub2Label.SetVisible(false)
	v.abLoopA, v.abLoopB = -1, -1
	v.player.SetABLoop(-1, -1)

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
	v.syncMiniPlayer()
	v.updateQueueNavState()

	if subtitlePath != "" {
		v.LoadSubtitleFile(subtitlePath, false, false)
	} else if localPath, isLocal := canonicalLocalPath(uriOrPath); isLocal {
		// Fix P2 bug: NEVER call os.ReadDir on HTTP/HTTPS URLs!
		dir := filepath.Dir(localPath)
		stem := strings.TrimSuffix(filepath.Base(localPath), filepath.Ext(localPath))
		if entries, err := os.ReadDir(dir); err == nil {
			for _, e := range entries {
				if e.IsDir() || strings.HasPrefix(e.Name(), ".") {
					continue
				}
				if state.MatchesSubtitleStem(stem, e.Name()) {
					v.LoadSubtitleFile(filepath.Join(dir, e.Name()), false, false)
					break
				}
			}
		}
	}

	v.recordInitialHistory(seekSec)
	v.renderOnce(true)
	v.publishMPRIS("Playing", seekSec, 0)
	v.app.SNI.SetStatusText(state.Tr("status.playing", "Playing") + " · " + title)
}

func (v *CinemaView) publishMPRIS(status string, posSec, durSec float64) {
	if v.app.MPRIS == nil {
		return
	}
	artURL := ""
	if v.activeArtwork != "" {
		if strings.HasPrefix(strings.ToLower(v.activeArtwork), "https://") || strings.HasPrefix(strings.ToLower(v.activeArtwork), "file://") {
			artURL = v.activeArtwork
		} else {
			artURL = "file://" + v.activeArtwork
		}
	}
	v.app.MPRIS.UpdateStateWithArt(status, v.activeTitle, "Scena Cinema", artURL, posSec, durSec, v.volScale.GetValue()/100.0)
}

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
	var artPtr *string
	var provPtr *string
	if v.activeArtwork != "" {
		ap := v.activeArtwork
		artPtr = &ap
		pr := "sidecar_poster"
		provPtr = &pr
	}
	_ = v.app.History.Record(coreabi.WatchHistoryEntry{
		ID:               entryID,
		SourcePluginID:   "com.scenaplayer.plugin.library",
		SourceKind:       kind,
		Title:            v.activeTitle,
		Subtitle:         &sub,
		ResumeTarget:     resumeTarget,
		ArtworkPathOrURL: artPtr,
		CoverProvenance:  provPtr,
		PositionSeconds:  posPtr,
	})
}

func (v *CinemaView) LoadSubtitleFile(path string, secondary, notify bool) {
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
	if secondary {
		v.cues2 = cues
	} else {
		v.cues = cues
	}
	if notify {
		v.mw.ShowToast(fmt.Sprintf("Loaded %d subtitle cue(s)", len(cues)))
	}
}

func (v *CinemaView) PromptSubtitleFile(secondary bool) {
	dlg := gtk.NewFileDialog()
	dlg.SetTitle(state.Tr("cinema.selectSubtitleFile", "Select Subtitle File"))
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := dlg.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil {
			return
		}
		if p := f.GetPath(); p != "" {
			v.LoadSubtitleFile(p, secondary, true)
		}
	})
	dlg.Open(&v.mw.Win.Window, nil, cb, token)
}

func (v *CinemaView) refreshTracksIfChanged() {
	if v.player == nil {
		return
	}
	tc := v.player.TrackCount()
	if tc == v.trackCountSeen {
		return
	}
	v.trackCountSeen = tc
	tracks := v.player.Tracks()
	v.suppressTracks = true
	defer func() { v.suppressTracks = false }()

	audioLabels := []string{}
	audioIDs := []int64{}
	var selAudio uint32
	subLabels := []string{state.Tr("subtitle.off", "Subs: Off")}
	subIDs := []int64{0}
	var selSub uint32

	for _, tr := range tracks {
		label := tr.Title
		if label == "" {
			label = tr.Lang
		}
		if label == "" {
			label = fmt.Sprintf("Track %d", tr.ID)
		}
		switch tr.Type {
		case "audio":
			if tr.Selected {
				selAudio = uint32(len(audioIDs))
			}
			audioLabels = append(audioLabels, "A: "+label)
			audioIDs = append(audioIDs, tr.ID)
		case "sub":
			if tr.Selected {
				selSub = uint32(len(subIDs))
			}
			subLabels = append(subLabels, "S: "+label)
			subIDs = append(subIDs, tr.ID)
		}
	}
	if len(audioLabels) == 0 {
		audioLabels = []string{state.Tr("audio.none", "Audio: Auto")}
		audioIDs = []int64{0}
	}
	v.audioTrackIDs = audioIDs
	v.subTrackIDs = subIDs
	v.audioDrop.SetModel(gtk.NewStringList(audioLabels))
	v.audioDrop.SetSelected(selAudio)
	v.subDrop.SetModel(gtk.NewStringList(subLabels))
	v.subDrop.SetSelected(selSub)
}

func (v *CinemaView) TogglePlayPause() {
	if v.player == nil {
		return
	}
	paused := v.player.TogglePause()
	v.SetPaused(paused)
}

func (v *CinemaView) SetPaused(paused bool) {
	if v.player == nil {
		return
	}
	v.player.SetPaused(paused)
	v.isPlaying = !paused
	snap := v.player.Snapshot()
	if paused {
		v.playBtn.SetIconName("media-playback-start-symbolic")
		v.publishMPRIS("Paused", snap.Position, snap.Duration)
		v.app.SNI.SetStatusText(state.Tr("status.paused", "Paused") + " · " + v.activeTitle)
	} else {
		v.playBtn.SetIconName("media-playback-pause-symbolic")
		v.publishMPRIS("Playing", snap.Position, snap.Duration)
		v.app.SNI.SetStatusText(state.Tr("status.playing", "Playing") + " · " + v.activeTitle)
	}
	v.syncMiniPlayer()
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
	v.sub2Label.SetVisible(false)
	v.stageStack.SetVisibleChildName("empty")
	v.publishMPRIS("Stopped", 0, 0)
	v.app.SNI.SetStatusText(state.Tr("app.tagline", "Media Theater"))
	v.syncMiniPlayer()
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
	if !v.sleepDeadline.IsZero() && time.Now().After(v.sleepDeadline) {
		v.sleepDeadline = time.Time{}
		v.sleepDrop.SetSelected(0)
		v.SetPaused(true)
		v.mw.ShowToast(state.Tr("sleepTimer.triggered", "Sleep timer paused playback."))
		return
	}
	if ev := v.player.PollEvents(); ev.ErrorMsg != "" {
		v.isPlaying = false
		v.playBtn.SetIconName("media-playback-start-symbolic")
		v.stageStack.SetVisibleChildName("empty")
		v.mw.ShowToast("Playback failed: " + ev.ErrorMsg)
		v.publishMPRIS("Stopped", 0, 0)
		return
	} else if ev.EOF {
		if v.activeEntryID != "" {
			snap := v.player.Snapshot()
			_ = v.app.History.UpdateProgress(v.activeEntryID, snap.Duration, snap.Duration, true)
		}
		if v.sleepEndOfTrack {
			v.sleepEndOfTrack = false
			v.sleepDrop.SetSelected(0)
			v.SetPaused(true)
			v.mw.ShowToast(state.Tr("sleepTimer.triggered", "Sleep timer paused playback."))
			return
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
	v.refreshTracksIfChanged()
	v.renderOnce(false)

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
		v.publishMPRIS(status, snap.Position, snap.Duration)
	}

	off := v.app.Prefs.Snapshot().SubtitleOffsetSec
	if len(v.cues) > 0 {
		active := ActiveSubtitleText(v.cues, snap.Position-off)
		v.subLabel.SetText(active)
		v.subLabel.SetVisible(active != "")
	}
	if len(v.cues2) > 0 {
		active2 := ActiveSubtitleText(v.cues2, snap.Position-off)
		v.sub2Label.SetText(active2)
		v.sub2Label.SetVisible(active2 != "")
	}
}

func (v *CinemaView) renderOnce(force bool) {
	if v.player == nil || v.surface == nil {
		return
	}
	v.surface.Present(force)
}

func (v *CinemaView) Close() {
	if v.timerID != 0 {
		glib.SourceRemove(v.timerID)
		v.timerID = 0
	}
	if v.miniWin != nil {
		v.miniWin.Destroy()
		v.miniWin = nil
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
