package ui

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/cefclient"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type pendingCEFFrame struct {
	bgra   []byte
	width  int
	height int
	stride int
}

type WebChannelView struct {
	Root            *gtk.Box
	app             *AppController
	mw              *MainWindow
	client          *cefclient.Client
	activeChannel   *models.ChannelInfo
	activeChannelID string
	activeProfileID string
	currentURL      string
	pendingBlockURL string
	pendingBlockHst string
	lastCrossURL    string
	picture         *gtk.Picture
	addressLbl      *gtk.Label
	isoBadge        *gtk.Label
	regionDrop      *gtk.DropDown
	regionIDs       []string
	suppressRegion  bool
	popupCloseBtn   *gtk.Button
	drmBanner       *adw.Banner
	blockedBanner   *adw.Banner
	crashBanner     *adw.Banner
	contentStack    *gtk.Stack
	fallbackStatus  *adw.StatusPage
	restartBtn      *gtk.Button
	backBtn         *gtk.Button
	fwdBtn          *gtk.Button
	backgroundMuted bool
	imCtx           *gtk.IMMulticontext

	// Single reusable GLib pump drains latest frame/events (ZERO per-frame IdleAdd allocations!).
	evMu            sync.Mutex
	pendingFrame    *pendingCEFFrame
	pendingEvs      []cefclient.Event
	pumpTimerID     uint32
	frameW          int
	frameH          int
	lastSentW       int
	lastSentH       int
	lastSentScale   float64
	lastCursorX     int
	lastCursorY     int
	lastMouseBtn    int
	heldMouseMods   int
	lastResizeCheck time.Time

	regionNotify  notifySlot
	onPump        glib.SourceFunc
	onBack        func(gtk.Button)
	onFwd         func(gtk.Button)
	onReload      func(gtk.Button)
	onHome        func(gtk.Button)
	onClearSess   func(gtk.Button)
	onClosePopup  func(gtk.Button)
	onOpenExt     func(gtk.Button)
	onRestart     func(gtk.Button)
	onAllowHost   func(adw.Banner)
	onCrashBanner func(adw.Banner)
	onCfgBtn      func(gtk.Button)
	onCfgWV       func(adw.Banner)
	onClick       func(gtk.GestureClick, int32, float64, float64)
	onRelease     func(gtk.GestureClick, int32, float64, float64)
	onMotion      func(gtk.EventControllerMotion, float64, float64)
	onScroll      func(gtk.EventControllerScroll, float64, float64) bool
	onKey         func(gtk.EventControllerKey, uint32, uint32, gdk.ModifierType) bool
	onFocusEnter  func(gtk.EventControllerFocus)
	onFocusLeave  func(gtk.EventControllerFocus)
	onIMCommit    func(gtk.IMContext, string)
}

func NewWebChannelView(app *AppController, mw *MainWindow) *WebChannelView {
	v := &WebChannelView{app: app, mw: mw, frameW: 1024, frameH: 640}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	v.Root = root

	nav := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	nav.AddCssClass("scena-toolbar-strip")

	backBtn := gtk.NewButtonFromIconName("go-previous-symbolic")
	backBtn.SetTooltipText(state.Tr("a11y.goBack", "Back"))
	setA11yLabel(backBtn, state.Tr("a11y.goBack", "Back"))
	backBtn.SetSensitive(false)
	v.backBtn = backBtn
	v.onBack = func(_ gtk.Button) {
		if v.client != nil {
			_ = v.client.Send(cefclient.Command{Type: "back"})
		}
	}
	backBtn.ConnectClicked(&v.onBack)

	fwdBtn := gtk.NewButtonFromIconName("go-next-symbolic")
	fwdBtn.SetTooltipText(state.Tr("a11y.goForward", "Forward"))
	setA11yLabel(fwdBtn, state.Tr("a11y.goForward", "Forward"))
	fwdBtn.SetSensitive(false)
	v.fwdBtn = fwdBtn
	v.onFwd = func(_ gtk.Button) {
		if v.client != nil {
			_ = v.client.Send(cefclient.Command{Type: "forward"})
		}
	}
	fwdBtn.ConnectClicked(&v.onFwd)

	reloadBtn := gtk.NewButtonFromIconName("view-refresh-symbolic")
	reloadBtn.SetTooltipText(state.Tr("a11y.reloadPage", "Reload channel"))
	setA11yLabel(reloadBtn, state.Tr("a11y.reloadPage", "Reload channel"))
	v.onReload = func(_ gtk.Button) {
		if v.client != nil {
			_ = v.client.Send(cefclient.Command{Type: "reload"})
		} else if v.activeChannel != nil {
			v.OpenChannel(*v.activeChannel, v.currentURL)
		}
	}
	reloadBtn.ConnectClicked(&v.onReload)

	homeBtn := gtk.NewButtonFromIconName("go-home-symbolic")
	homeBtn.SetTooltipText(state.Tr("a11y.channelHome", "Channel home"))
	setA11yLabel(homeBtn, state.Tr("a11y.channelHome", "Channel home"))
	v.onHome = func(_ gtk.Button) {
		if v.activeChannel == nil {
			return
		}
		target := v.effectiveHomeURL(*v.activeChannel)
		if v.client != nil {
			_ = v.client.Send(cefclient.Command{Type: "navigate", URL: target})
		} else {
			v.OpenChannel(*v.activeChannel, target)
		}
	}
	homeBtn.ConnectClicked(&v.onHome)

	addr := gtk.NewLabel("https://")
	addr.AddCssClass("scena-address-bar")
	addr.SetXalign(0)
	addr.SetEllipsize(pango.EllipsizeEndValue)
	addr.SetHexpand(true)
	v.addressLbl = addr

	// Region picker (shown only for channels with >1 region preset, P1-9).
	regionDrop := gtk.NewDropDown(gtk.NewStringList([]string{}), nil)
	regionDrop.SetTooltipText(state.Tr("a11y.channelRegionPreset", "Select channel region"))
	setA11yLabel(regionDrop, state.Tr("a11y.channelRegionPreset", "Select channel region"))
	regionDrop.SetVisible(false)
	v.regionDrop = regionDrop
	v.regionNotify.watchUint(&regionDrop.Object, regionDrop.GetSelected, func(sel uint32) {
		if v.suppressRegion || v.activeChannel == nil {
			return
		}
		idx := int(sel)
		if idx < 0 || idx >= len(v.regionIDs) {
			return
		}
		rid := v.regionIDs[idx]
		if err := v.app.Prefs.SetSelectedRegion(v.activeChannel.PluginID(), rid); err != nil {
			v.mw.ShowToast("Failed to save region: " + err.Error())
			return
		}
		ch := *v.activeChannel
		v.OpenChannel(ch, v.effectiveHomeURL(ch))
	})

	iso := gtk.NewLabel("Default")
	iso.SetEllipsize(pango.EllipsizeEndValue)
	iso.AddCssClass("scena-chip-badge")
	v.isoBadge = iso

	popupCloseBtn := gtk.NewButtonFromIconName("window-close-symbolic")
	popupCloseBtn.SetTooltipText(state.Tr("a11y.closeSignInPopup", "Close sign-in popup"))
	setA11yLabel(popupCloseBtn, state.Tr("a11y.closeSignInPopup", "Close sign-in popup"))
	popupCloseBtn.AddCssClass("flat")
	popupCloseBtn.SetVisible(false)
	v.onClosePopup = func(_ gtk.Button) {
		if v.client != nil {
			_ = v.client.Send(cefclient.Command{Type: "close_popup"})
		}
	}
	popupCloseBtn.ConnectClicked(&v.onClosePopup)
	v.popupCloseBtn = popupCloseBtn

	clearSessBtn := gtk.NewButtonFromIconName("edit-clear-symbolic")
	clearSessBtn.SetTooltipText(state.Tr("settings.clearChannelSession", "Clear this channel's cookies & storage (host-scoped)"))
	setA11yLabel(clearSessBtn, state.Tr("settings.clearChannelSession", "Clear channel session"))
	clearSessBtn.AddCssClass("flat")
	v.onClearSess = func(_ gtk.Button) { v.ConfirmClearChannelSession() }
	clearSessBtn.ConnectClicked(&v.onClearSess)

	extBtn := gtk.NewButtonFromIconName("web-browser-symbolic")
	extBtn.SetTooltipText(state.Tr("a11y.openInBrowser", "Open current channel in system browser"))
	setA11yLabel(extBtn, state.Tr("a11y.openInBrowser", "Open in system browser"))
	extBtn.AddCssClass("flat")
	v.onOpenExt = func(_ gtk.Button) { v.OpenInSystemBrowser() }
	extBtn.ConnectClicked(&v.onOpenExt)

	nav.Append(&backBtn.Widget)
	nav.Append(&fwdBtn.Widget)
	nav.Append(&reloadBtn.Widget)
	nav.Append(&homeBtn.Widget)
	nav.Append(&addr.Widget)
	nav.Append(&regionDrop.Widget)
	nav.Append(&iso.Widget)
	nav.Append(&popupCloseBtn.Widget)
	nav.Append(&clearSessBtn.Widget)
	nav.Append(&extBtn.Widget)
	root.Append(&nav.Widget)

	drmBanner := adw.NewBanner("Widevine CDM not configured — runtime discovery only (zero bundled DRM binaries).")
	drmBanner.SetButtonLabel("Configure Widevine CDM…")
	drmBanner.SetRevealed(false)
	v.onCfgWV = func(_ adw.Banner) { mw.OpenPreferences() }
	drmBanner.ConnectButtonClicked(&v.onCfgWV)
	v.drmBanner = drmBanner
	root.Append(&drmBanner.Widget)

	// Blocked-host banner with one-click Allow Host (only revealed on real blocked events).
	blockedBanner := adw.NewBanner("")
	blockedBanner.SetButtonLabel("")
	blockedBanner.SetRevealed(false)
	v.onAllowHost = func(_ adw.Banner) {
		if v.activeChannel == nil || v.pendingBlockHst == "" {
			return
		}
		host := v.pendingBlockHst
		targetURL := v.pendingBlockURL
		if v.app.ChannelsState != nil {
			if err := v.app.ChannelsState.AddExtraAllowedHost(v.activeChannel.PluginID(), host); err != nil {
				v.mw.ShowToast("Failed to save allowed host: " + err.Error())
				return
			}
		}
		_ = v.app.Prefs.AddExtraAllowedHost(v.activeChannel.PluginID(), host)
		v.blockedBanner.SetRevealed(false)
		v.pendingBlockHst = ""
		v.pendingBlockURL = ""
		if v.client != nil {
			_ = v.client.Send(cefclient.Command{Type: "allow_host", Host: host})
			if targetURL != "" {
				_ = v.client.Send(cefclient.Command{Type: "navigate", URL: targetURL})
			}
		} else {
			v.OpenChannel(*v.activeChannel, targetURL)
		}
		v.mw.ShowToast("Allowed host: " + host)
	}
	blockedBanner.ConnectButtonClicked(&v.onAllowHost)
	v.blockedBanner = blockedBanner
	root.Append(&blockedBanner.Widget)

	// Crash/disconnect recovery banner with Restart button (P1-8).
	crashBanner := adw.NewBanner("WebChannel process stopped unexpectedly.")
	crashBanner.SetButtonLabel("Restart Channel")
	crashBanner.SetRevealed(false)
	v.onCrashBanner = func(_ adw.Banner) { v.RestartActiveChannel() }
	crashBanner.ConnectButtonClicked(&v.onCrashBanner)
	v.crashBanner = crashBanner
	root.Append(&crashBanner.Widget)

	stack := gtk.NewStack()
	stack.SetVexpand(true)
	stack.SetHexpand(true)
	v.contentStack = stack

	pic := gtk.NewPicture()
	pic.SetCanShrink(true)
	pic.SetHexpand(true)
	pic.SetVexpand(true)
	pic.SetFocusable(true)
	pic.SetContentFit(gtk.ContentFitContainValue)
	v.picture = pic

	// Input forwarding mapped through ContentFitContain letterbox transform (real press/release + all buttons).
	click := gtk.NewGestureClick()
	click.SetButton(0)
	v.onClick = func(g gtk.GestureClick, nPress int32, x, y float64) {
		pic.GrabFocus()
		if v.client == nil {
			return
		}
		bx, by, ok := v.mapWidgetToBrowser(x, y)
		if !ok {
			return
		}
		btn := int(g.GetCurrentButton())
		if btn < 1 || btn > 3 {
			btn = 1
		}
		v.lastMouseBtn = btn
		v.heldMouseMods |= MouseButtonFlag(btn)
		v.lastCursorX, v.lastCursorY = bx, by
		_ = v.client.Send(cefclient.Command{Type: "mouse_click", X: bx, Y: by, Button: btn, Modifiers: v.heldMouseMods, MouseUp: false, ClickCount: int(nPress)})
	}
	v.onRelease = func(g gtk.GestureClick, nPress int32, x, y float64) {
		if v.client == nil {
			return
		}
		bx, by, ok := v.mapWidgetToBrowser(x, y)
		if !ok {
			bx, by = v.lastCursorX, v.lastCursorY
		} else {
			v.lastCursorX, v.lastCursorY = bx, by
		}
		btn := int(g.GetCurrentButton())
		if btn < 1 || btn > 3 {
			btn = v.lastMouseBtn
		}
		if btn < 1 || btn > 3 {
			btn = 1
		}
		v.heldMouseMods &^= MouseButtonFlag(btn)
		_ = v.client.Send(cefclient.Command{Type: "mouse_click", X: bx, Y: by, Button: btn, Modifiers: v.heldMouseMods, MouseUp: true, ClickCount: int(nPress)})
	}
	click.ConnectPressed(&v.onClick)
	click.ConnectReleased(&v.onRelease)
	pic.AddController(&click.EventController)

	motion := gtk.NewEventControllerMotion()
	v.onMotion = func(_ gtk.EventControllerMotion, x, y float64) {
		if v.client != nil {
			if bx, by, ok := v.mapWidgetToBrowser(x, y); ok {
				v.lastCursorX, v.lastCursorY = bx, by
				_ = v.client.Send(cefclient.Command{Type: "mouse_move", X: bx, Y: by, Modifiers: v.heldMouseMods})
			}
		}
	}
	motion.ConnectMotion(&v.onMotion)
	pic.AddController(&motion.EventController)

	scroll := gtk.NewEventControllerScroll(gtk.EventControllerScrollBothAxesValue)
	v.onScroll = func(_ gtk.EventControllerScroll, dx, dy float64) bool {
		if v.client == nil {
			return false
		}
		_ = v.client.Send(cefclient.Command{
			Type:   "mouse_wheel",
			X:      v.lastCursorX,
			Y:      v.lastCursorY,
			DeltaX: int(-dx * 40),
			DeltaY: int(-dy * 40),
		})
		return true
	}
	scroll.ConnectScroll(&v.onScroll)
	pic.AddController(&scroll.EventController)

	// Proper GDK->Windows VK translation + Unicode/CJK + GtkIMMulticontext client widget & focus hooks.
	imCtx := gtk.NewIMMulticontext()
	imCtx.SetClientWidget(&pic.Widget)
	v.imCtx = imCtx
	v.onIMCommit = func(_ gtk.IMContext, committed string) {
		if v.client == nil || committed == "" {
			return
		}
		_ = v.client.Send(cefclient.Command{Type: "ime_commit", Text: committed})
	}
	imCtx.ConnectCommit(&v.onIMCommit)

	focus := gtk.NewEventControllerFocus()
	v.onFocusEnter = func(_ gtk.EventControllerFocus) {
		if v.imCtx != nil {
			v.imCtx.FocusIn()
		}
	}
	v.onFocusLeave = func(_ gtk.EventControllerFocus) {
		v.heldMouseMods = 0
		if v.imCtx != nil {
			v.imCtx.FocusOut()
		}
	}
	focus.ConnectEnter(&v.onFocusEnter)
	focus.ConnectLeave(&v.onFocusLeave)
	pic.AddController(&focus.EventController)

	key := gtk.NewEventControllerKey()
	key.SetImContext(&imCtx.IMContext)
	v.onKey = func(_ gtk.EventControllerKey, keyval, _ uint32, mods gdk.ModifierType) bool {
		if v.client == nil {
			return false
		}
		// Let shell-level shortcuts (Ctrl+Q/O/W/,/F/1..9 and Ctrl+Alt+Shift+H) propagate to the window.
		ctrl := (mods & gdk.ControlMaskValue) != 0
		if ctrl {
			switch keyval {
			case 'q', 'Q', 'o', 'O', 'w', 'W', ',', 'f', 'F',
				'1', '2', '3', '4', '5', '6', '7', '8', '9':
				return false
			case 'h', 'H':
				if (mods&gdk.AltMaskValue) != 0 && (mods&gdk.ShiftMaskValue) != 0 {
					return false
				}
			}
		}
		uni := rune(gdk.KeyvalToUnicode(keyval))
		vk, txt, cefMods := TranslateGDKKeyToCEF(keyval, uni, uint32(mods))
		if vk == 0 && txt == "" {
			return false
		}
		_ = v.client.Send(cefclient.Command{Type: "key", KeyCode: vk, Modifiers: cefMods, Text: txt})
		return true
	}
	key.ConnectKeyPressed(&v.onKey)
	pic.AddController(&key.EventController)

	fb := adw.NewStatusPage()
	fb.SetIconName("dialog-password-symbolic")
	fb.SetTitle(state.Tr("webChannel.drmRequiresWidevine", "DRM Playback Requires Widevine CDM"))
	fb.SetDescription(state.Tr("settings.drmNoBundledNote", "Scena never bundles proprietary Google Widevine binaries. Configure an existing local CDM in Preferences, or open this channel directly in your system browser."))
	fbBtns := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceMD)
	fbBtns.SetHalign(gtk.AlignCenterValue)

	restartBtn := gtk.NewButtonWithLabel(state.Tr("webChannel.reload", "Restart Channel"))
	restartBtn.AddCssClass("pill")
	restartBtn.AddCssClass("suggested-action")
	restartBtn.SetVisible(false)
	v.onRestart = func(_ gtk.Button) { v.RestartActiveChannel() }
	restartBtn.ConnectClicked(&v.onRestart)
	v.restartBtn = restartBtn

	cfgBtn := gtk.NewButtonWithLabel(state.Tr("webChannel.configureWidevine", "Configure Widevine CDM…"))
	cfgBtn.AddCssClass("pill")
	v.onCfgBtn = func(_ gtk.Button) { v.mw.OpenPreferences() }
	cfgBtn.ConnectClicked(&v.onCfgBtn)
	openBtn := gtk.NewButtonWithLabel(state.Tr("webChannel.openInBrowser", "Open in System Browser"))
	openBtn.AddCssClass("pill")
	openBtn.ConnectClicked(&v.onOpenExt)
	fbBtns.Append(&restartBtn.Widget)
	fbBtns.Append(&cfgBtn.Widget)
	fbBtns.Append(&openBtn.Widget)
	fb.SetChild(&fbBtns.Widget)
	v.fallbackStatus = fb

	stack.AddNamed(&pic.Widget, "osr")
	stack.AddNamed(&fb.Widget, "fallback")
	stack.SetVisibleChildName("fallback")
	root.Append(&stack.Widget)

	v.onPump = func(_ uintptr) bool {
		v.drainPendingOnUI()
		return true
	}
	v.pumpTimerID = glib.TimeoutAdd(16, &v.onPump, 0)
	return v
}

func (v *WebChannelView) effectiveHomeURL(ch models.ChannelInfo) string {
	sel := v.app.Prefs.GetSelectedRegion(ch.PluginID(), ch.Descriptor.DefaultRegionID)
	if sel != "" {
		for _, r := range ch.Descriptor.RegionPresets {
			if r.ID == sel && r.HomeURL != "" {
				return r.HomeURL
			}
		}
	}
	return ch.Descriptor.HomeURL
}

func (v *WebChannelView) effectiveAllowedHosts(ch models.ChannelInfo) []string {
	hosts := append([]string(nil), ch.Descriptor.AllowedHosts...)
	sel := v.app.Prefs.GetSelectedRegion(ch.PluginID(), ch.Descriptor.DefaultRegionID)
	if sel != "" {
		for _, r := range ch.Descriptor.RegionPresets {
			if r.ID == sel {
				hosts = append(hosts, r.AllowedHosts...)
			}
		}
	}
	return hosts
}

func (v *WebChannelView) currentScaleFactor() float64 {
	if v.picture != nil {
		return ClampScaleFactor(float64(v.picture.GetScaleFactor()))
	}
	return 1.0
}

// mapWidgetToBrowser converts GtkPicture widget coords through ContentFitContain letterboxing.
func (v *WebChannelView) mapWidgetToBrowser(wx, wy float64) (int, int, bool) {
	sf := v.lastSentScale
	if sf < 1.0 {
		sf = v.currentScaleFactor()
	}
	return MapWidgetToBrowserScaled(
		wx, wy,
		float64(v.picture.GetWidth()),
		float64(v.picture.GetHeight()),
		float64(v.frameW),
		float64(v.frameH),
		sf,
	)
}

// SetBackgroundPaused mutes/pauses on stage switch AND unmutes/resumes cleanly on return (P0-2, P1-7).
func (v *WebChannelView) SetBackgroundPaused(paused, muted bool) {
	v.backgroundMuted = muted
	if v.client == nil {
		return
	}
	_ = v.client.Send(cefclient.Command{Type: "mute", Muted: cefclient.BoolPtr(muted)})
	if paused {
		_ = v.client.Send(cefclient.Command{Type: "pause_media"})
	} else {
		_ = v.client.Send(cefclient.Command{Type: "resume_media"})
	}
}

func (v *WebChannelView) ToggleMediaPlayPause() {
	if v.client != nil {
		_ = v.client.Send(cefclient.Command{Type: "toggle_play_pause"})
	}
}

func (v *WebChannelView) SyncColorScheme(dark bool) {
	if v.client != nil {
		_ = v.client.Send(cefclient.Command{Type: "set_theme", DarkMode: cefclient.BoolPtr(dark)})
	}
}

func (v *WebChannelView) RefreshWidevineBanner() {
	if v.activeChannel == nil {
		return
	}
	wv := v.app.WidevineStatus()
	if v.activeChannel.DrmProtected && !wv.Found {
		v.drmBanner.SetTitle("Widevine CDM not configured — runtime discovery only (zero bundled DRM binaries).")
		v.drmBanner.SetRevealed(true)
	} else {
		v.drmBanner.SetRevealed(false)
	}
}

func (v *WebChannelView) updateRegionPicker(ch models.ChannelInfo) {
	v.suppressRegion = true
	defer func() { v.suppressRegion = false }()
	if len(ch.Descriptor.RegionPresets) <= 1 {
		v.regionIDs = nil
		v.regionDrop.SetVisible(false)
		return
	}
	labels := make([]string, len(ch.Descriptor.RegionPresets))
	ids := make([]string, len(ch.Descriptor.RegionPresets))
	sel := v.app.Prefs.GetSelectedRegion(ch.PluginID(), ch.Descriptor.DefaultRegionID)
	selIdx := uint32(0)
	for i, r := range ch.Descriptor.RegionPresets {
		labels[i] = r.Label
		ids[i] = r.ID
		if r.ID == sel {
			selIdx = uint32(i)
		}
	}
	v.regionIDs = ids
	v.regionDrop.SetModel(gtk.NewStringList(labels))
	v.regionDrop.SetSelected(selIdx)
	v.regionDrop.SetVisible(true)
}

func (v *WebChannelView) currentViewportSize() (int, int) {
	w := int(v.picture.GetWidth())
	h := int(v.picture.GetHeight())
	if w < 320 || h < 240 {
		if v.mw != nil && v.mw.Win != nil {
			ww := int(v.mw.Win.GetWidth()) - 280
			wh := int(v.mw.Win.GetHeight()) - 140
			if ww >= 480 && wh >= 320 {
				return ww, wh
			}
		}
		return 1024, 640
	}
	return w, h
}

func (v *WebChannelView) ShutdownClient() {
	v.heldMouseMods = 0
	if v.client != nil {
		v.client.Close()
		v.client = nil
	}
	v.activeChannelID = ""
	v.activeProfileID = ""
	v.evMu.Lock()
	v.pendingFrame = nil
	v.pendingEvs = nil
	v.evMu.Unlock()
}

func (v *WebChannelView) ensurePumpTimer() {
	if v.pumpTimerID == 0 {
		v.pumpTimerID = glib.TimeoutAdd(16, &v.onPump, 0)
	}
}

// RebindActiveIfMatches restarts the running helper when Secret, Isolated, or ExtraAllowedHosts changes.
// When crossing a profile boundary (e.g. Secret -> Default), navigates to homeURL rather than replaying a private URL.
func (v *WebChannelView) RebindActiveIfMatches(pluginID string) {
	if v.activeChannel == nil || !strings.EqualFold(v.activeChannel.PluginID(), pluginID) {
		return
	}
	if v.client == nil {
		return
	}
	ch := *v.activeChannel
	prevProfile := v.activeProfileID
	isSecret := v.app.IsChannelSecret(ch.PluginID())
	useIsolated := v.app.Prefs.IsChannelIsolated(ch.PluginID())
	nextProfile, _, _ := state.EffectiveProfileUUID(ch, isSecret, useIsolated, v.app.Catalog.DefaultProfileUUID, v.app.Catalog.SecretProfileUUID)
	targetURL := v.currentURL
	if prevProfile != "" && prevProfile != nextProfile {
		targetURL = v.effectiveHomeURL(ch)
	}
	v.ShutdownClient()
	v.OpenChannel(ch, targetURL)
}

func (v *WebChannelView) RestartActiveChannel() {
	if v.activeChannel == nil {
		return
	}
	ch := *v.activeChannel
	url := v.currentURL
	v.ShutdownClient()
	v.OpenChannel(ch, url)
}

func (v *WebChannelView) ConfirmClearChannelSession() {
	if v.activeChannel == nil {
		return
	}
	ch := *v.activeChannel
	selRegion := v.app.Prefs.GetSelectedRegion(ch.PluginID(), ch.Descriptor.DefaultRegionID)
	owned := state.OwnedNonSharedHosts(ch, selRegion)
	if len(owned) == 0 {
		v.mw.ShowToast("No channel-specific domains available to clear safely.")
		return
	}
	v.mw.ConfirmDestructive(
		"Clear "+ch.Name()+" Session?",
		"Removes cookies and site storage scoped strictly to "+ch.Name()+" domains ("+strings.Join(owned, ", ")+") without wiping unrelated logins.",
		"Clear Session",
		func() {
			if v.client == nil {
				v.mw.ShowToast("Cannot clear session: " + ch.Name() + " is not currently open.")
				return
			}
			if err := v.client.Send(cefclient.Command{Type: "clear_host_data", Hosts: owned}); err != nil {
				v.mw.ShowToast("Failed to clear session: " + err.Error())
				return
			}
			_ = v.client.Send(cefclient.Command{Type: "reload"})
			v.mw.ShowToast("Clearing session for " + ch.Name() + " (awaiting confirmation)…")
		},
	)
}

func (v *WebChannelView) OpenChannel(ch models.ChannelInfo, overrideURL string) {
	v.ensurePumpTimer()
	// Reset stale blocked/cross-plugin state on every channel navigation.
	v.pendingBlockHst = ""
	v.pendingBlockURL = ""
	v.lastCrossURL = ""
	v.activeChannel = &ch
	v.updateRegionPicker(ch)
	targetURL := v.effectiveHomeURL(ch)
	if overrideURL != "" {
		targetURL = overrideURL
	} else if v.app.Opts.ChannelURL != "" {
		targetURL = v.app.Opts.ChannelURL
	}
	v.currentURL = targetURL
	v.addressLbl.SetText(targetURL)

	// Unified Shared Profile (§6): normal channels share Default, secret channels share Secret,
	// opt-in per-channel isolated toggle uses ch.DataStoreUUID.
	isSecret := v.app.IsChannelSecret(ch.PluginID())
	useIsolated := v.app.Prefs.IsChannelIsolated(ch.PluginID())
	profileUUID, mode, badgeLabel := state.EffectiveProfileUUID(
		ch, isSecret, useIsolated,
		v.app.Catalog.DefaultProfileUUID,
		v.app.Catalog.SecretProfileUUID,
	)
	if ch.DrmProtected {
		v.isoBadge.SetText("DRM · " + badgeLabel)
		v.isoBadge.RemoveCssClass("scena-chip-badge")
		v.isoBadge.AddCssClass("scena-drm-badge")
	} else if mode == "isolated" || mode == "secret" {
		v.isoBadge.SetText(badgeLabel)
		v.isoBadge.RemoveCssClass("scena-chip-badge")
		v.isoBadge.AddCssClass("scena-drm-badge")
	} else {
		v.isoBadge.SetText(badgeLabel)
		v.isoBadge.RemoveCssClass("scena-drm-badge")
		v.isoBadge.AddCssClass("scena-chip-badge")
	}

	v.blockedBanner.SetRevealed(false)
	v.crashBanner.SetRevealed(false)
	v.restartBtn.SetVisible(false)
	v.popupCloseBtn.SetVisible(false)
	v.RefreshWidevineBanner()

	wv := v.app.WidevineStatus()
	darkMode := v.app.IsDarkMode()
	// Restart helper when switching channelID, profileUUID, or Widevine path so policies stay strict
	// while cookies/SSO persist cleanly in the shared profile directory.
	reused, err := v.ensureClientForChannel(ch.PluginID(), profileUUID, wv.Path, darkMode)
	if err != nil {
		v.fallbackStatus.SetTitle("CEF Helper Unavailable")
		v.fallbackStatus.SetDescription(err.Error() + " — You can open this channel in your system browser.")
		v.restartBtn.SetVisible(true)
		v.contentStack.SetVisibleChildName("fallback")
		return
	}

	var cmd cefclient.Command
	if reused {
		cmd = cefclient.Command{Type: "navigate", URL: targetURL}
	} else {
		vw, vh := v.currentViewportSize()
		sf := v.currentScaleFactor()
		v.lastSentW, v.lastSentH, v.lastSentScale = vw, vh, sf
		cachePath := filepath.Join(v.app.Prefs.WebChannelsRoot(), profileUUID)
		var titleSel, subSel, coverSel []string
		var coverTplJSON string
		if ch.Descriptor.RecentlyEnjoyed != nil {
			if ch.Descriptor.RecentlyEnjoyed.DomSelectors != nil {
				titleSel = ch.Descriptor.RecentlyEnjoyed.DomSelectors.Title
				subSel = ch.Descriptor.RecentlyEnjoyed.DomSelectors.Subtitle
				coverSel = ch.Descriptor.RecentlyEnjoyed.DomSelectors.CoverImage
			}
			if len(ch.Descriptor.RecentlyEnjoyed.CoverURLTemplates) > 0 {
				if b, err := json.Marshal(ch.Descriptor.RecentlyEnjoyed.CoverURLTemplates); err == nil {
					coverTplJSON = string(b)
				}
			}
		}
		darkScheme, darkStorageJS := buildDarkThemeHints(ch.Descriptor.DarkTheme)
		userScript, customCSS := loadChannelUserAssets(ch.ManifestPath)
		cmd = cefclient.Command{
			Type:               "open",
			ChannelID:          ch.PluginID(),
			StoreUUID:          profileUUID,
			CachePath:          cachePath,
			URL:                targetURL,
			AllowedHosts:       v.effectiveAllowedHosts(ch),
			AuthHosts:          ch.Descriptor.AuthHosts,
			ExtraAllowedHosts:  v.app.GetExtraAllowedHosts(ch.PluginID()),
			DarkMode:           cefclient.BoolPtr(darkMode),
			Width:              vw,
			Height:             vh,
			ScaleFactor:        sf,
			TitleSelectors:     titleSel,
			SubSelectors:       subSel,
			CoverSelectors:     coverSel,
			UserAgent:          ch.Descriptor.UserAgent,
			DarkThemeScheme:    darkScheme,
			DarkThemeStorageJS: darkStorageJS,
			CoverTemplatesJSON: coverTplJSON,
			UserScript:         userScript,
			CustomCSS:          customCSS,
		}
	}
	if err := v.client.Send(cmd); err != nil {
		v.mw.ShowToast("CEF command failed: " + err.Error())
		v.restartBtn.SetVisible(true)
		v.contentStack.SetVisibleChildName("fallback")
		return
	}
	// Explicitly sync unmuted state on return (fixes P0-2 permanent mute!).
	_ = v.client.Send(cefclient.Command{Type: "mute", Muted: cefclient.BoolPtr(v.backgroundMuted)})
	v.contentStack.SetVisibleChildName("osr")
}

func (v *WebChannelView) ensureClientForChannel(channelID, profileUUID, widevineDir string, darkMode bool) (bool, error) {
	if v.client != nil {
		if v.activeChannelID == channelID && v.activeProfileID == profileUUID && v.client.WidevineDir() == widevineDir {
			return true, nil
		}
		v.client.Close()
		v.client = nil
		v.evMu.Lock()
		v.pendingFrame = nil
		v.pendingEvs = nil
		v.evMu.Unlock()
	}
	var c *cefclient.Client
	var err error
	c, err = cefclient.Start("", widevineDir, profileUUID, darkMode, func(ev cefclient.Event) {
		v.enqueueEvent(c, ev)
	})
	if err != nil {
		return false, err
	}
	v.client = c
	v.activeChannelID = channelID
	v.activeProfileID = profileUUID
	return false, nil
}

// Runs on IPC reader goroutine: zero GTK/GLib callback allocation.
func (v *WebChannelView) enqueueEvent(c *cefclient.Client, ev cefclient.Event) {
	if ev.Type == "frame" {
		if c == nil {
			return
		}
		bgra, err := c.ReadFrameBGRA(ev.ShmPath, ev.Width, ev.Height, ev.Stride)
		if err != nil || len(bgra) == 0 {
			return
		}
		v.evMu.Lock()
		v.pendingFrame = &pendingCEFFrame{bgra: bgra, width: ev.Width, height: ev.Height, stride: ev.Stride}
		v.evMu.Unlock()
		return
	}
	v.evMu.Lock()
	v.pendingEvs = append(v.pendingEvs, ev)
	v.evMu.Unlock()
}

func (v *WebChannelView) drainPendingOnUI() {
	// Dynamic "resize" IPC when widget allocation or HiDPI scale changes (replaces hardcoded 980x620, P1-9).
	if v.client != nil && time.Since(v.lastResizeCheck) > 120*time.Millisecond {
		v.lastResizeCheck = time.Now()
		w := int(v.picture.GetWidth())
		h := int(v.picture.GetHeight())
		sf := v.currentScaleFactor()
		if w >= 320 && h >= 240 && (math.Abs(float64(w-v.lastSentW)) >= 2 || math.Abs(float64(h-v.lastSentH)) >= 2 || sf != v.lastSentScale) {
			v.lastSentW, v.lastSentH, v.lastSentScale = w, h, sf
			_ = v.client.Send(cefclient.Command{Type: "resize", Width: w, Height: h, ScaleFactor: sf})
		}
	}

	v.evMu.Lock()
	frame := v.pendingFrame
	v.pendingFrame = nil
	evs := v.pendingEvs
	v.pendingEvs = nil
	v.evMu.Unlock()

	if frame != nil {
		v.frameW = frame.width
		v.frameH = frame.height
		bytes := glib.NewBytes(frame.bgra, uint(len(frame.bgra)))
		tex := gdk.NewMemoryTexture(int32(frame.width), int32(frame.height), gdk.MemoryB8g8r8a8PremultipliedValue, bytes, uint(frame.stride))
		v.picture.SetPaintable(tex)
		tex.Unref()
		bytes.Unref()
		v.contentStack.SetVisibleChildName("osr")
	}

	for _, ev := range evs {
		switch ev.Type {
		case "ready":
			if v.client != nil {
				_ = v.client.Send(cefclient.Command{Type: "mute", Muted: cefclient.BoolPtr(v.backgroundMuted)})
			}
		case "nav":
			if ev.URL != "" {
				v.currentURL = ev.URL
				v.addressLbl.SetText(ev.URL)
			}
			v.backBtn.SetSensitive(ev.CanGoBack)
			v.fwdBtn.SetSensitive(ev.CanGoForward)
		case "popup_open":
			v.popupCloseBtn.SetVisible(true)
			v.mw.ShowToast("Sign-in popup opened")
		case "popup_closed":
			v.popupCloseBtn.SetVisible(false)
		case "blocked":
			// Cross-plugin routing (e.g., Mini4K -> IMDb, P1-9).
			if v.activeChannel != nil && ev.URL != "" && ev.URL != v.lastCrossURL {
				if target := v.app.Catalog.FindChannelForURL(ev.URL, v.activeChannel.PluginID(), v.app.Prefs.IsChannelEnabled); target != nil {
					v.lastCrossURL = ev.URL
					v.mw.OpenChannelAtURL(target.Slug, ev.URL)
					v.mw.ShowToast("Opened in " + target.Name())
					return
				}
			}
			v.pendingBlockURL = ev.URL
			v.pendingBlockHst = ev.BlockedHost
			v.blockedBanner.SetTitle(fmt.Sprintf("Blocked host '%s' outside channel allowlist.", ev.BlockedHost))
			v.blockedBanner.SetButtonLabel("Allow Host")
			v.blockedBanner.SetRevealed(true)
		case "error":
			// Hide Allow Host action and clear pending blocked state on load errors.
			v.pendingBlockURL = ""
			v.pendingBlockHst = ""
			v.blockedBanner.SetButtonLabel("")
			v.blockedBanner.SetTitle(fmt.Sprintf("Channel load failed (%s). Use Open in Browser if network-restricted.", ev.ErrorText))
			v.blockedBanner.SetRevealed(true)
		case "media":
			v.recordMediaEvent(ev)
		case "session_cleared":
			name := "channel"
			if v.activeChannel != nil {
				name = v.activeChannel.Name()
			}
			if ev.Reason == "cookies_and_storage" {
				v.mw.ShowToast("Session cleared (cookies & storage) for " + name)
			} else {
				v.mw.ShowToast("Cookies cleared for " + name + " (other origin storage preserved)")
			}
		case "disconnected":
			// Clear crash/disconnect recovery UI instead of frozen black frame (P1-8).
			v.client = nil
			v.activeChannelID = ""
			v.backBtn.SetSensitive(false)
			v.fwdBtn.SetSensitive(false)
			v.popupCloseBtn.SetVisible(false)
			detail := ev.ErrorText
			if detail == "" {
				detail = "IPC connection closed"
			}
			v.crashBanner.SetTitle("WebChannel process stopped (" + detail + ").")
			v.crashBanner.SetRevealed(true)
			v.fallbackStatus.SetTitle("WebChannel Process Stopped")
			v.fallbackStatus.SetDescription("The browser helper exited unexpectedly (" + detail + "). Click Restart Channel to resume.")
			v.restartBtn.SetVisible(true)
			v.contentStack.SetVisibleChildName("fallback")
		}
	}
}

func (v *WebChannelView) recordMediaEvent(ev cefclient.Event) {
	if v.activeChannel == nil || v.app.Kernel == nil || ev.URL == "" {
		return
	}
	if v.app.IsChannelSecret(v.activeChannel.PluginID()) {
		return
	}
	item, err := v.app.Kernel.ParseWatchURL(ev.URL, ev.Title, ev.OGImageURL, v.activeChannel.Descriptor, ev.Subtitle, ev.ArtworkStrat)
	if err != nil || item == nil {
		return
	}
	artURL := item.ArtworkURL
	selRegion := v.app.Prefs.GetSelectedRegion(v.activeChannel.PluginID(), v.activeChannel.Descriptor.DefaultRegionID)
	policy := "none"
	if v.activeChannel.Descriptor.RecentlyEnjoyed != nil && v.activeChannel.Descriptor.RecentlyEnjoyed.RefererPolicy != "" {
		policy = v.activeChannel.Descriptor.RecentlyEnjoyed.RefererPolicy
	}
	if cov, cErr := v.app.Kernel.ResolveCover(&v.activeChannel.Descriptor, item.CanonicalURL, policy, selRegion); cErr == nil {
		if (artURL == nil || *artURL == "") && cov.TemplateCoverURL != nil && *cov.TemplateCoverURL != "" {
			artURL = cov.TemplateCoverURL
		}
		if artURL != nil && *artURL != "" && cov.RefererURL != nil && *cov.RefererURL != "" && v.mw != nil && v.mw.RecentlyEnjoyed != nil {
			v.mw.RecentlyEnjoyed.covers.resolveLocalWithReferer(*artURL, *cov.RefererURL, nil)
		}
	}
	entryID := v.app.History.CanonicalID("channel", "", "", item.PluginID, item.ContentID)
	sub := v.activeChannel.Name()
	if item.Subtitle != nil && *item.Subtitle != "" {
		sub = *item.Subtitle
		if !strings.Contains(sub, v.activeChannel.Name()) {
			sub = sub + " · " + v.activeChannel.Name()
		}
	}
	var aspPtr *string
	if v.activeChannel.CoverAspect != "" {
		as := v.activeChannel.CoverAspect
		aspPtr = &as
	}
	_ = v.app.History.Record(coreabi.WatchHistoryEntry{
		ID:               entryID,
		SourcePluginID:   item.PluginID,
		SourceKind:       "webChannel",
		Title:            item.Title,
		Subtitle:         &sub,
		ResumeTarget:     item.CanonicalURL,
		ArtworkPathOrURL: artURL,
		CoverAspect:      aspPtr,
		CoverProvenance:  item.ArtworkStrategy,
	})
}

func (v *WebChannelView) OpenInSystemBrowser() {
	target := v.currentURL
	if target == "" && v.activeChannel != nil {
		target = v.effectiveHomeURL(*v.activeChannel)
	}
	if target == "" {
		return
	}
	launcher := gtk.NewUriLauncher(target)
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		ok, err := launcher.LaunchFinish(wrapAsyncResult(resPtr))
		if err != nil || !ok {
			msg := "Could not open URL in system browser"
			if err != nil {
				msg += ": " + err.Error()
			}
			v.mw.ShowToast(msg)
		}
	})
	launcher.Launch(&v.mw.Win.Window, nil, cb, token)
}

func buildDarkThemeHints(dt *coreabi.WebChannelDarkThemeConfig) (scheme, storageJS string) {
	if dt == nil {
		return "", ""
	}
	if dt.ColorScheme != nil {
		scheme = *dt.ColorScheme
	}
	var parts []string
	for k, val := range dt.LocalStorage {
		kj, _ := json.Marshal(k)
		vj, _ := json.Marshal(val)
		parts = append(parts, fmt.Sprintf("try{localStorage.setItem(%s,%s);}catch(_){}", string(kj), string(vj)))
	}
	for _, ck := range dt.Cookies {
		if ck.Name == "" {
			continue
		}
		cv, _ := json.Marshal(ck.Name + "=" + ck.Value + "; path=/; SameSite=Lax")
		parts = append(parts, fmt.Sprintf("try{document.cookie=%s;}catch(_){}", string(cv)))
	}
	if len(parts) > 0 {
		storageJS = "(() => {" + strings.Join(parts, "") + "})();"
	}
	return scheme, storageJS
}

func loadChannelUserAssets(manifestPath string) (userScript, customCSS string) {
	if manifestPath == "" {
		return "", ""
	}
	dir := filepath.Dir(manifestPath)
	realDir, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return "", ""
	}
	readCapped := func(name string) string {
		p := filepath.Join(dir, name)
		lst, err := os.Lstat(p)
		if err != nil || lst.Mode()&os.ModeSymlink != 0 || lst.IsDir() || lst.Size() > 256*1024 {
			return ""
		}
		realFile, err := filepath.EvalSymlinks(p)
		if err != nil || filepath.Dir(realFile) != realDir {
			return ""
		}
		b, err := os.ReadFile(realFile)
		if err != nil {
			return ""
		}
		return string(b)
	}
	return readCapped("userscript.js"), readCapped("custom.css")
}

func (v *WebChannelView) Close() {
	if v.pumpTimerID != 0 {
		glib.SourceRemove(v.pumpTimerID)
		v.pumpTimerID = 0
	}
	if v.client != nil {
		v.client.Close()
		v.client = nil
	}
}
