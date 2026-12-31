package ui

import (
	"context"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gio"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/extplugin"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type MainWindow struct {
	App          *AppController
	Win          *adw.ApplicationWindow
	SplitView    *adw.NavigationSplitView
	ToastOverlay *adw.ToastOverlay
	ContentStack *gtk.Stack
	ContentTitle *adw.WindowTitle
	Sidebar      *SidebarView
	Banner       *adw.Banner
	MigBanner    *adw.Banner

	imdbPillBtn    *gtk.Button
	imdbPillLbl    *gtk.Label
	doubanPillBtn  *gtk.Button
	doubanPillLbl  *gtk.Label
	activeRatings  *state.TitleRatingsResult
	onIMDbPill     func(gtk.Button)
	onDoubanPill   func(gtk.Button)

	RecentlyEnjoyed *RecentlyEnjoyedView
	Cinema          *CinemaView
	LocalMedia      *LocalMediaView
	Podcasts        *PodcastsView
	VideoWall       *VideoWallView
	WebChannel      *WebChannelView

	prefsDlg          *PreferencesDialogHolder
	shortcutsDlg      *adw.Dialog
	streamURLDlg      *adw.AlertDialog
	streamURLEnt      *gtk.Entry
	onStreamURLResp   func(adw.AlertDialog, string)
	confirmDlg        *adw.AlertDialog
	confirmAction     func()
	onConfirmResponse func(adw.AlertDialog, string)

	navHistory        *navHistoryStack
	inHistoryJump     bool
	navBackBtn        *gtk.Button
	navFwdBtn         *gtk.Button
	onNavBack         func(gtk.Button)
	onNavForward      func(gtk.Button)
	activeRoute       models.Route
	activeMediaStage  string
	narrowMode        bool
	sidebarHiddenWide bool
	hiddenMutedWeb    bool
	forceQuitting     bool

	// Keep signal callbacks alive for the window lifetime (purego maxCB safety).
	fullscreenNotify    notifySlot
	onCloseRequest      func(gtk.Window) bool
	onBreakpointApply   func(adw.Breakpoint)
	onBreakpointUnapply func(adw.Breakpoint)
	onSidebarToggle     func(gtk.Button)
	onOpenPrefs         func(gtk.Button)
	onOpenFile          func(gtk.Button)
	onMigDismiss        func(adw.Banner)
	onKeyPressed        func(gtk.EventControllerKey, uint32, uint32, gdk.ModifierType) bool
	onQuitKeyPressed    func(gtk.EventControllerKey, uint32, uint32, gdk.ModifierType) bool
	onQuitKeyReleased   func(gtk.EventControllerKey, uint32, uint32, gdk.ModifierType)
	onQuitFocusLeave    func(gtk.EventControllerFocus)
}

func NewMainWindow(appCtrl *AppController) *MainWindow {
	mw := &MainWindow{
		App:              appCtrl,
		activeRoute:      models.Route{Kind: "recently-enjoyed"},
		activeMediaStage: "cinema",
		navHistory:       newNavHistoryStack(models.Route{Kind: "recently-enjoyed"}),
	}

	win := adw.NewApplicationWindow(&appCtrl.AdwApp.Application)
	win.SetTitle(state.Tr("app.name", "Scena"))
	defW, defH := int32(WindowDefaultWidth), int32(WindowDefaultHeight)
	if snap := appCtrl.Prefs.Snapshot(); snap.WindowWidth >= WindowMinWidth && snap.WindowHeight >= WindowMinHeight {
		defW, defH = int32(snap.WindowWidth), int32(snap.WindowHeight)
	}
	win.SetDefaultSize(defW, defH)
	win.SetSizeRequest(WindowMinWidth, WindowMinHeight)
	mw.Win = win
	mw.fullscreenNotify.watchBool(&win.Object, win.IsFullscreen, func(fs bool) {
		if mw.App != nil && mw.App.SNI != nil {
			mw.App.SNI.SetSuspended(fs)
		}
	})
	mw.onCloseRequest = func(_ gtk.Window) bool {
		if !mw.forceQuitting && mw.App != nil && mw.App.Prefs.Snapshot().CloseToTray &&
			mw.App.SNI != nil && mw.App.SNI.IsRegistered() {
			mw.HideToTray()
			return true
		}
		return false
	}
	win.ConnectCloseRequest(&mw.onCloseRequest)

	toastOverlay := adw.NewToastOverlay()
	mw.ToastOverlay = toastOverlay

	split := adw.NewNavigationSplitView()
	split.SetMinSidebarWidth(220)
	split.SetMaxSidebarWidth(300)
	split.SetSidebarWidthFraction(0.22)
	mw.SplitView = split

	// Adaptive breakpoint: collapse sidebar smoothly at <= 760sp while tracking narrowMode (P0-6).
	cond := adw.BreakpointConditionParse("max-width: 760sp")
	bp := adw.NewBreakpoint(cond)
	mw.onBreakpointApply = func(_ adw.Breakpoint) {
		mw.narrowMode = true
		mw.SplitView.SetCollapsed(true)
		mw.SplitView.SetShowContent(true)
	}
	mw.onBreakpointUnapply = func(_ adw.Breakpoint) {
		mw.narrowMode = false
		mw.SplitView.SetCollapsed(mw.sidebarHiddenWide)
		mw.SplitView.SetShowContent(true)
	}
	bp.ConnectApply(&mw.onBreakpointApply)
	bp.ConnectUnapply(&mw.onBreakpointUnapply)
	win.AddBreakpoint(bp)

	// Sidebar pane.
	sidebarTV := adw.NewToolbarView()
	sidebarHeader := adw.NewHeaderBar()
	sidebarTitle := adw.NewWindowTitle(state.Tr("app.name", "Scena"), "")
	sidebarHeader.SetTitleWidget(&sidebarTitle.Widget)

	menu := gio.NewMenu()
	menu.Append(state.Tr("action.openFile", "Open Media File…"), "win.open-file")
	menu.Append(state.Tr("action.openURL", "Open Stream URL…"), "win.open-url")
	menu.Append(state.Tr("action.closeMedia", "Close Media"), "win.close-media")
	menu.Append(state.Tr("nav.revealSecretPlugins", "Toggle Secret Channels"), "app.toggle-secret")
	menu.Append(state.Tr("updates.checkForUpdates", "Check for Updates…"), "app.check-updates")
	menu.Append(state.Tr("nav.settings", "Preferences"), "app.preferences")
	menu.Append(state.Tr("tray.quit", "Quit Scena"), "app.quit")
	menuBtn := gtk.NewMenuButton()
	menuBtn.SetIconName("open-menu-symbolic")
	menuBtn.SetTooltipText(state.Tr("a11y.mainMenu", "Main menu"))
	setA11yLabel(menuBtn, state.Tr("a11y.mainMenu", "Main menu"))
	menuBtn.SetMenuModel(&menu.MenuModel)
	menuBtn.SetPrimary(true)
	sidebarHeader.PackEnd(&menuBtn.Widget)
	sidebarTV.AddTopBar(&sidebarHeader.Widget)

	mw.Sidebar = NewSidebarView(
		appCtrl.Catalog.Channels,
		appCtrl.IsChannelVisible,
		func(route models.Route) {
			mw.Navigate(route)
			if mw.SplitView.GetCollapsed() {
				mw.SplitView.SetShowContent(true)
			}
		},
	)
	mw.Sidebar.SetCallbacks(mw.handleSidebarContextAction, mw.handleSidebarInlineMute)
	mw.RebuildSidebar()
	sidebarTV.SetContent(&mw.Sidebar.Root.Widget)
	sidebarPage := adw.NewNavigationPage(&sidebarTV.Widget, state.Tr("app.name", "Scena"))
	split.SetSidebar(sidebarPage)

	// Content pane.
	contentTV := adw.NewToolbarView()
	contentHeader := adw.NewHeaderBar()
	mw.ContentTitle = adw.NewWindowTitle(state.Tr("nav.recentlyWatched", "Recently Enjoyed"), "")
	contentHeader.SetTitleWidget(&mw.ContentTitle.Widget)

	sidebarToggle := gtk.NewButtonFromIconName("sidebar-show-symbolic")
	sidebarToggle.SetTooltipText(state.Tr("a11y.toggleSidebar", "Toggle navigation sidebar"))
	setA11yLabel(sidebarToggle, state.Tr("a11y.toggleSidebar", "Toggle navigation sidebar"))
	mw.onSidebarToggle = func(_ gtk.Button) {
		nextCollapsed, nextShow := NextSidebarState(mw.narrowMode, mw.SplitView.GetCollapsed(), mw.SplitView.GetShowContent())
		if !mw.narrowMode {
			mw.sidebarHiddenWide = nextCollapsed
		}
		mw.SplitView.SetCollapsed(nextCollapsed)
		mw.SplitView.SetShowContent(nextShow)
	}
	sidebarToggle.ConnectClicked(&mw.onSidebarToggle)
	contentHeader.PackStart(&sidebarToggle.Widget)
	mw.navBackBtn, mw.navFwdBtn = mw.buildNavHistoryButtons()
	contentHeader.PackStart(&mw.navBackBtn.Widget)
	contentHeader.PackStart(&mw.navFwdBtn.Widget)

	imdbBtn, imdbLbl := makeRatingPillButton("scena-ch-imdb-symbolic", "scena-header-rating-imdb")
	mw.imdbPillBtn = imdbBtn
	mw.imdbPillLbl = imdbLbl
	mw.onIMDbPill = func(_ gtk.Button) { mw.OpenActiveIMDb() }
	imdbBtn.ConnectClicked(&mw.onIMDbPill)
	contentHeader.PackEnd(&imdbBtn.Widget)

	doubanBtn, doubanLbl := makeRatingPillButton("scena-ch-douban-symbolic", "scena-header-rating-douban")
	mw.doubanPillBtn = doubanBtn
	mw.doubanPillLbl = doubanLbl
	mw.onDoubanPill = func(_ gtk.Button) { mw.OpenActiveDouban() }
	doubanBtn.ConnectClicked(&mw.onDoubanPill)
	contentHeader.PackEnd(&doubanBtn.Widget)

	openFileBtn := gtk.NewButtonFromIconName("document-open-symbolic")
	openFileBtn.SetTooltipText(state.Tr("action.openFile", "Open local media file"))
	setA11yLabel(openFileBtn, state.Tr("action.openFile", "Open local media file"))
	mw.onOpenFile = func(_ gtk.Button) {
		mw.PromptOpenMediaFile()
	}
	openFileBtn.ConnectClicked(&mw.onOpenFile)
	contentHeader.PackEnd(&openFileBtn.Widget)

	prefsBtn := gtk.NewButtonFromIconName("emblem-system-symbolic")
	prefsBtn.SetTooltipText(state.Tr("nav.settings", "Preferences") + " (Ctrl+,)")
	setA11yLabel(prefsBtn, state.Tr("nav.settings", "Preferences"))
	mw.onOpenPrefs = func(_ gtk.Button) {
		mw.OpenPreferences()
	}
	prefsBtn.ConnectClicked(&mw.onOpenPrefs)
	contentHeader.PackEnd(&prefsBtn.Widget)
	contentTV.AddTopBar(&contentHeader.Widget)

	bodyBox := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	mw.Banner = adw.NewBanner("")
	mw.Banner.SetRevealed(false)
	bodyBox.Append(&mw.Banner.Widget)

	if errText := appCtrl.KernelError(); errText != "" {
		mw.Banner.SetTitle(state.Tr("settings.coreUnavailable", "Core unavailable") + ": " + errText)
		mw.Banner.SetRevealed(true)
	} else if pErr := appCtrl.Prefs.CorruptError(); pErr != "" {
		mw.Banner.SetTitle(pErr)
		mw.Banner.SetRevealed(true)
	}

	// Honest one-time Unified Shared Profile migration notice when legacy per-channel UUID dirs exist (§6).
	mw.MigBanner = adw.NewBanner(state.Tr("settings.unifiedSharedProfile", "Unified Shared Profile"))
	mw.MigBanner.SetButtonLabel(state.Tr("action.dismiss", "Dismiss"))
	mw.MigBanner.SetRevealed(false)
	mw.onMigDismiss = func(_ adw.Banner) {
		mw.MigBanner.SetRevealed(false)
		_ = appCtrl.Prefs.Update(func(p *models.Preferences) { p.ProfileMigrationNoticeDismissed = true })
	}
	mw.MigBanner.ConnectButtonClicked(&mw.onMigDismiss)
	bodyBox.Append(&mw.MigBanner.Widget)
	if !appCtrl.Prefs.Snapshot().ProfileMigrationNoticeDismissed {
		if legacy := state.DetectLegacyProfileDirs(appCtrl.Prefs.WebChannelsRoot(), appCtrl.Catalog.DefaultProfileUUID, appCtrl.Catalog.SecretProfileUUID); len(legacy) > 0 {
			mw.MigBanner.SetRevealed(true)
		}
	}

	stack := gtk.NewStack()
	stack.SetVexpand(true)
	stack.SetHexpand(true)
	if appCtrl.isSnapshotMode {
		stack.SetTransitionType(gtk.StackTransitionTypeNoneValue)
	} else {
		stack.SetTransitionType(gtk.StackTransitionTypeCrossfadeValue)
	}
	mw.ContentStack = stack

	mw.RecentlyEnjoyed = NewRecentlyEnjoyedView(appCtrl, mw)
	mw.Cinema = NewCinemaView(appCtrl, mw)
	mw.LocalMedia = NewLocalMediaView(appCtrl, mw)
	mw.Podcasts = NewPodcastsView(appCtrl, mw)
	mw.VideoWall = NewVideoWallView(appCtrl, mw)
	mw.WebChannel = NewWebChannelView(appCtrl, mw)

	stack.AddNamed(&mw.RecentlyEnjoyed.Root.Widget, "recently-enjoyed")
	stack.AddNamed(&mw.Cinema.Root.Widget, "cinema")
	stack.AddNamed(&mw.LocalMedia.Root.Widget, "local-media")
	stack.AddNamed(&mw.Podcasts.Root.Widget, "podcasts")
	stack.AddNamed(&mw.VideoWall.Root.Widget, "videowall")
	stack.AddNamed(&mw.WebChannel.Root.Widget, "webchannel")

	bodyBox.Append(&stack.Widget)
	contentTV.SetContent(&bodyBox.Widget)
	contentPage := adw.NewNavigationPage(&contentTV.Widget, state.Tr("nav.recentlyWatched", "Recently Enjoyed"))
	split.SetContent(contentPage)

	toastOverlay.SetChild(&split.Widget)
	win.SetContent(&toastOverlay.Widget)

	// Window-level keyboard shortcuts: Cinema transport, fullscreen Esc, Ctrl+F search, Ctrl+1..9 nav.
	keyCtrl := gtk.NewEventControllerKey()
	mw.onKeyPressed = func(_ gtk.EventControllerKey, keyval uint32, _ uint32, mods gdk.ModifierType) bool {
		ctrl := (mods & gdk.ControlMaskValue) != 0
		alt := (mods & gdk.AltMaskValue) != 0
		if alt && !ctrl {
			if keyval == uint32(gdk.KEY_Left) {
				return mw.NavigateBack()
			}
			if keyval == uint32(gdk.KEY_Right) {
				return mw.NavigateForward()
			}
		}
		if ctrl {
			switch keyval {
			case 'f', 'F':
				if mw.activeRoute.Kind == "recently-enjoyed" && mw.RecentlyEnjoyed != nil {
					mw.RecentlyEnjoyed.FocusSearch()
					return true
				}
				if mw.activeRoute.Kind == "local-media" && mw.LocalMedia != nil {
					mw.LocalMedia.FocusSearch()
					return true
				}
				if mw.activeRoute.Kind == "channel" && mw.WebChannel != nil {
					mw.WebChannel.ShowFindBar()
					return true
				}
			case '/', '?':
				mw.ShowShortcutsDialog()
				return true
			case 'i', 'I':
				if mw.activeRoute.Kind == "cinema" && mw.Cinema != nil {
					mw.Cinema.ToggleInspector()
					return true
				}
			case '+', '=':
				if mw.activeRoute.Kind == "channel" && mw.WebChannel != nil {
					mw.WebChannel.AdjustZoom(0.5)
					return true
				}
			case '-', '_':
				if mw.activeRoute.Kind == "channel" && mw.WebChannel != nil {
					mw.WebChannel.AdjustZoom(-0.5)
					return true
				}
			case '0':
				if mw.activeRoute.Kind == "channel" && mw.WebChannel != nil {
					mw.WebChannel.ResetZoom()
					return true
				}
			case 'z', 'Z':
				if mw.activeRoute.Kind == "videowall" && mw.VideoWall != nil {
					return mw.VideoWall.UndoTrash()
				}
			case '1':
				mw.Navigate(models.Route{Kind: "recently-enjoyed"})
				return true
			case '2':
				mw.Navigate(models.Route{Kind: "cinema"})
				return true
			case '3':
				mw.Navigate(models.Route{Kind: "local-media"})
				return true
			case '4':
				mw.Navigate(models.Route{Kind: "videowall"})
				return true
			case '5':
				mw.Navigate(models.Route{Kind: "podcasts"})
				return true
			case '6', '7', '8', '9':
				idx := int(keyval - '6')
				if mw.App.ChannelsState != nil {
					pins := mw.App.ChannelsState.Snapshot().PinnedIDs
					if idx < len(pins) {
						if ch := mw.App.Catalog.FindByPluginID(pins[idx]); ch != nil {
							mw.Navigate(models.Route{Kind: "channel", ChannelID: ch.Slug})
							return true
						}
					}
				}
			}
		}
		if mw.activeRoute.Kind == "cinema" {
			return mw.Cinema.HandleKey(keyval, mods)
		}
		if mw.activeRoute.Kind == "videowall" {
			return mw.VideoWall.HandleKey(keyval, mods)
		}
		if keyval == '?' {
			mw.ShowShortcutsDialog()
			return true
		}
		if keyval == uint32(gdk.KEY_Escape) {
			if mw.activeRoute.Kind == "channel" && mw.WebChannel != nil && mw.WebChannel.findRev != nil && mw.WebChannel.findRev.GetRevealChild() {
				mw.WebChannel.HideFindBar()
				return true
			}
			if win.IsFullscreen() {
				win.Unfullscreen()
				return true
			}
		}
		return false
	}
	keyCtrl.ConnectKeyPressed(&mw.onKeyPressed)
	win.AddController(&keyCtrl.EventController)

	// Capture-phase Ctrl+Q guard blocks key auto-repeat from counting as a second press.
	quitKeyCtrl := gtk.NewEventControllerKey()
	quitKeyCtrl.SetPropagationPhase(gtk.PhaseCaptureValue)
	mw.onQuitKeyPressed = func(_ gtk.EventControllerKey, keyval uint32, _ uint32, mods gdk.ModifierType) bool {
		if (mods&gdk.ControlMaskValue) == 0 || (keyval != 'q' && keyval != 'Q') {
			return false
		}
		if mw.App == nil {
			return false
		}
		if mw.App.QuitProtection == nil {
			mw.App.QuitProtection = NewQuitProtectionPolicy(QuitProtectionWindow, nil)
		}
		if !mw.App.QuitProtection.BeginQuitKeyPress() {
			return true
		}
		mw.App.handleQuitShortcut()
		return true
	}
	mw.onQuitKeyReleased = func(_ gtk.EventControllerKey, keyval uint32, _ uint32, _ gdk.ModifierType) {
		if mw.App == nil || mw.App.QuitProtection == nil {
			return
		}
		if keyval == 'q' || keyval == 'Q' || keyval == uint32(gdk.KEY_Control_L) || keyval == uint32(gdk.KEY_Control_R) {
			mw.App.QuitProtection.ReleaseQuitKey()
		}
	}
	quitKeyCtrl.ConnectKeyPressed(&mw.onQuitKeyPressed)
	quitKeyCtrl.ConnectKeyReleased(&mw.onQuitKeyReleased)
	win.AddController(&quitKeyCtrl.EventController)

	quitFocusCtrl := gtk.NewEventControllerFocus()
	mw.onQuitFocusLeave = func(_ gtk.EventControllerFocus) {
		if mw.App != nil && mw.App.QuitProtection != nil {
			mw.App.QuitProtection.ReleaseQuitKey()
		}
	}
	quitFocusCtrl.ConnectLeave(&mw.onQuitFocusLeave)
	win.AddController(&quitFocusCtrl.EventController)

	mw.Sidebar.SelectRoute(mw.activeRoute)
	mw.ContentStack.SetVisibleChildName("recently-enjoyed")
	return mw
}

func (mw *MainWindow) ShowToast(msg string) {
	t := adw.NewToast(msg)
	t.SetTimeout(4)
	mw.ToastOverlay.AddToast(t)
}

// PresentMain clears any armed quit-protection state, restores muted web audio without forcing
// playback resume, and brings the main window to the foreground.
func (mw *MainWindow) PresentMain() {
	if mw.App != nil {
		mw.App.cancelQuitArm()
		if mw.App.QuitProtection != nil {
			mw.App.QuitProtection.ReleaseQuitKey()
		}
	}
	if mw.hiddenMutedWeb {
		mw.hiddenMutedWeb = false
		if mw.WebChannel != nil && mw.WebChannel.activeChannel != nil {
			muted := mw.isChannelMuted(mw.WebChannel.activeChannel.PluginID())
			mw.WebChannel.SetBackgroundMuted(muted)
		}
	}
	mw.Win.Present()
}

// HideToTray pauses non-audio video stages and hides the main window when the SNI tray icon is
// registered. If no tray watcher is available, it closes the window instead of stranding audio.
func (mw *MainWindow) HideToTray() {
	if mw.App != nil {
		mw.App.cancelQuitArm()
	}
	if mw.App == nil || mw.App.SNI == nil || !mw.App.SNI.IsRegistered() {
		mw.Win.Close()
		return
	}
	if mw.activeMediaStage == "videowall" && mw.VideoWall != nil {
		mw.VideoWall.SetPaused(true)
	} else if mw.activeMediaStage == "webchannel" && mw.WebChannel != nil {
		mw.hiddenMutedWeb = true
		mw.WebChannel.SetBackgroundPaused(true, true)
	} else if mw.Cinema != nil && !isAudioOnlyURI(mw.Cinema.activeURI) {
		mw.Cinema.SetPaused(true)
	}
	mw.Win.SetVisible(false)
}

func (mw *MainWindow) isChannelMuted(pluginID string) bool {
	if pluginID == "" || mw.App == nil || mw.App.Prefs == nil {
		return false
	}
	return slices.Contains(mw.App.Prefs.Snapshot().MutedChannelIDs, pluginID)
}

func (mw *MainWindow) applyAudioExclusion(destKind string) {
	mw.applyAudioExclusionForChannel(destKind, "")
}

func (mw *MainWindow) applyAudioExclusionForChannel(destKind, pluginID string) {
	plan := PlanStageAudio(destKind)
	mw.activeMediaStage = plan.ActiveStage
	if plan.PauseCinema {
		mw.Cinema.PauseForOtherStage()
	}
	if plan.PauseVideoWall {
		mw.VideoWall.SetStageActive(false)
	} else {
		mw.VideoWall.SetStageActive(true)
	}
	if plan.PauseWebChannel || plan.MuteWebChannel {
		mw.WebChannel.SetBackgroundPaused(plan.PauseWebChannel, plan.MuteWebChannel)
	} else {
		muted := destKind == "channel" && mw.isChannelMuted(pluginID)
		mw.WebChannel.SetBackgroundPaused(false, muted)
	}
}

// ActiveStagePlayPause routes MPRIS2 / SNI tray PlayPause to whichever stage is active (P1-13).
func (mw *MainWindow) ActiveStagePlayPause() {
	switch mw.activeMediaStage {
	case "videowall":
		mw.VideoWall.TogglePlayPause()
	case "webchannel":
		mw.WebChannel.ToggleMediaPlayPause()
	default:
		mw.Cinema.TogglePlayPause()
	}
}

func (mw *MainWindow) ActiveStageSetPaused(paused bool) {
	switch mw.activeMediaStage {
	case "videowall":
		mw.VideoWall.SetPaused(paused)
	case "webchannel":
		mw.WebChannel.SetBackgroundPaused(paused, paused)
	default:
		mw.Cinema.SetPaused(paused)
	}
}

func (mw *MainWindow) ActiveStageStop() {
	switch mw.activeMediaStage {
	case "videowall":
		mw.VideoWall.Stop()
	case "webchannel":
		mw.WebChannel.SetBackgroundPaused(true, true)
	default:
		mw.Cinema.Stop()
	}
}

func (mw *MainWindow) Navigate(route models.Route) {
	mw.activeRoute = route
	switch route.Kind {
	case "recently-enjoyed":
		mw.applyAudioExclusion("recently-enjoyed")
		mw.ContentTitle.SetTitle(state.Tr("nav.recentlyWatched", "Recently Enjoyed"))
		mw.ContentTitle.SetSubtitle("")
		mw.UpdateHeaderRatings(nil)
		mw.RecentlyEnjoyed.Refresh()
		mw.ContentStack.SetVisibleChildName("recently-enjoyed")
	case "cinema":
		mw.applyAudioExclusion("cinema")
		mw.ContentTitle.SetTitle(state.Tr("nav.nowPlaying", "Cinema Player"))
		mw.ContentTitle.SetSubtitle("")
		mw.RefreshHeaderRatingsVisibility()
		mw.ContentStack.SetVisibleChildName("cinema")
	case "local-media":
		mw.applyAudioExclusion("local-media")
		mw.ContentTitle.SetTitle(state.Tr("nav.localMedia", "Local Media"))
		mw.ContentTitle.SetSubtitle("")
		mw.UpdateHeaderRatings(nil)
		mw.LocalMedia.Refresh()
		mw.ContentStack.SetVisibleChildName("local-media")
	case "podcasts":
		mw.applyAudioExclusion("podcasts")
		mw.ContentTitle.SetTitle(state.Tr("nav.podcasts", "Podcasts"))
		mw.ContentTitle.SetSubtitle("")
		mw.UpdateHeaderRatings(nil)
		mw.Podcasts.Refresh()
		mw.ContentStack.SetVisibleChildName("podcasts")
	case "videowall":
		mw.applyAudioExclusion("videowall")
		mw.ContentTitle.SetTitle(state.Tr("nav.tubeWall", "Video Wall"))
		mw.ContentTitle.SetSubtitle("")
		mw.UpdateHeaderRatings(nil)
		mw.VideoWall.Refresh()
		mw.ContentStack.SetVisibleChildName("videowall")
	case "settings":
		mw.OpenPreferences()
		return
	case "channel":
		ch := mw.App.Catalog.FindBySlug(route.ChannelID)
		if ch == nil {
			ch = mw.App.Catalog.FindByPluginID(route.ChannelID)
		}
		if ch == nil {
			mw.ShowToast(state.Tr("webChannel.notFound", "Channel not found: ") + route.ChannelID)
			return
		}
		if !mw.App.IsChannelEnabled(ch.PluginID()) {
			mw.ShowToast(ch.Name() + " — " + state.Tr("settings.webChannelsDisabledBanner", "disabled in Preferences"))
			return
		}
		mw.applyAudioExclusionForChannel("channel", ch.PluginID())
		mw.ContentTitle.SetTitle(ch.Name())
		mw.ContentTitle.SetSubtitle(primaryChannelHost(*ch))
		mw.WebChannel.OpenChannel(*ch, "")
		mw.ContentStack.SetVisibleChildName("webchannel")
	}
	if mw.narrowMode {
		mw.SplitView.SetShowContent(true)
	}
	if !mw.inHistoryJump {
		mw.navHistory.Push(route)
	}
	mw.syncNavButtons()
	mw.Sidebar.SelectRoute(route)
}

func (mw *MainWindow) OpenChannelAtURL(slugOrID, targetURL string) {
	ch := mw.App.Catalog.FindBySlug(slugOrID)
	if ch == nil {
		ch = mw.App.Catalog.FindByPluginID(slugOrID)
	}
	if ch == nil {
		mw.ShowToast(state.Tr("webChannel.notFound", "Channel not found: ") + slugOrID)
		return
	}
	if !mw.App.IsChannelVisible(ch.PluginID()) {
		mw.ShowToast(ch.Name() + " — " + state.Tr("settings.webChannelsDisabledBanner", "disabled or hidden"))
		return
	}
	mw.applyAudioExclusionForChannel("channel", ch.PluginID())
	mw.activeRoute = models.Route{Kind: "channel", ChannelID: ch.Slug}
	mw.ContentTitle.SetTitle(ch.Name())
	mw.ContentTitle.SetSubtitle(primaryChannelHost(*ch))
	mw.WebChannel.OpenChannel(*ch, targetURL)
	mw.ContentStack.SetVisibleChildName("webchannel")
	if mw.narrowMode {
		mw.SplitView.SetShowContent(true)
	}
	if !mw.inHistoryJump {
		mw.navHistory.Push(mw.activeRoute)
	}
	mw.syncNavButtons()
	mw.Sidebar.SelectRoute(mw.activeRoute)
}

func (mw *MainWindow) PlayInCinema(uriOrPath, title, subtitlePath string, seekSec float64) {
	mw.Navigate(models.Route{Kind: "cinema"})
	mw.Cinema.OpenMedia(uriOrPath, title, subtitlePath, seekSec)
}

func (mw *MainWindow) OpenPreferences() {
	if mw.prefsDlg == nil {
		mw.prefsDlg = NewPreferencesDialogHolder(mw.App, mw)
	}
	mw.prefsDlg.Refresh()
	mw.prefsDlg.isOpen = true
	mw.prefsDlg.Dialog.Present(&mw.Win.Widget)
}

// ConfirmDestructive reuses a SINGLE AdwAlertDialog instance across the window lifetime (zero purego leak).
func (mw *MainWindow) ConfirmDestructive(heading, body, confirmLabel string, onConfirm func()) {
	if mw.confirmDlg == nil {
		dlg := adw.NewAlertDialog(heading, body)
		dlg.AddResponse("cancel", state.Tr("panel.cancel", "Cancel"))
		dlg.AddResponse("confirm", confirmLabel)
		dlg.SetResponseAppearance("confirm", adw.ResponseDestructiveValue)
		dlg.SetDefaultResponse("cancel")
		dlg.SetCloseResponse("cancel")
		mw.onConfirmResponse = func(_ adw.AlertDialog, resp string) {
			fn := mw.confirmAction
			mw.confirmAction = nil
			if resp == "confirm" && fn != nil {
				fn()
			}
		}
		dlg.ConnectResponse(&mw.onConfirmResponse)
		mw.confirmDlg = dlg
	} else {
		mw.confirmDlg.SetHeading(heading)
		mw.confirmDlg.SetBody(body)
		mw.confirmDlg.SetResponseLabel("confirm", confirmLabel)
	}
	mw.confirmAction = onConfirm
	mw.confirmDlg.Present(&mw.Win.Widget)
}

func (mw *MainWindow) PromptOpenMediaFile() {
	dlg := gtk.NewFileDialog()
	dlg.SetTitle(state.Tr("action.openFile", "Open Media File"))
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		file, err := dlg.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || file == nil {
			return
		}
		if path := file.GetPath(); path != "" {
			mw.PlayInCinema(path, "", "", 0)
		}
	})
	dlg.Open(&mw.Win.Window, nil, cb, token)
}

// ResolveAndPlayXiaoyuzhou resolves an HTTPS Xiaoyuzhou (小宇宙) episode page via Rust core and plays audio in Cinema.
func (mw *MainWindow) ResolveAndPlayXiaoyuzhou(rawURL string) {
	if mw == nil || mw.App == nil || mw.App.Podcasts == nil {
		return
	}
	mw.ShowToast(state.Tr("inspector.channelLoading", "Resolving Xiaoyuzhou episode…"))
	go func() {
		meta, err := mw.App.Podcasts.ResolveXiaoyuzhouEpisode(rawURL)
		mw.App.dispatchUI(func() {
			if err != nil {
				mw.ShowToast(state.Tr("podcasts.subscribeFailedPrefix", "Resolve failed: ") + err.Error())
				return
			}
			title := ""
			if meta.Title != nil {
				title = *meta.Title
			}
			art := ""
			if meta.ImageURL != nil {
				art = *meta.ImageURL
			}
			mw.Navigate(models.Route{Kind: "cinema"})
			mw.Cinema.OpenMediaWithArtwork(meta.AudioURL, title, "", art, 0)
		})
	}()
}

// PromptOpenStreamURL opens an HTTPS stream URL dialog resolved via Xiaoyuzhou parser or extplugin.ResolveURL (yt-dlp).
func (mw *MainWindow) PromptOpenStreamURL() {
	if mw.streamURLDlg == nil {
		dlg := adw.NewAlertDialog(state.Tr("action.openURL", "Open Stream URL…"), state.Tr("cinema.openURLHint", "Enter an https:// stream or video page URL:"))
		ent := gtk.NewEntry()
		ent.SetPlaceholderText("https://")
		dlg.SetExtraChild(&ent.Widget)
		dlg.AddResponse("cancel", state.Tr("panel.cancel", "Cancel"))
		dlg.AddResponse("open", state.Tr("action.open", "Open"))
		dlg.SetResponseAppearance("open", adw.ResponseSuggestedValue)
		dlg.SetDefaultResponse("open")
		dlg.SetCloseResponse("cancel")
		mw.streamURLEnt = ent
		mw.onStreamURLResp = func(_ adw.AlertDialog, resp string) {
			if resp != "open" {
				return
			}
			raw := strings.TrimSpace(mw.streamURLEnt.GetText())
			if !strings.HasPrefix(strings.ToLower(raw), "https://") {
				mw.ShowToast(state.Tr("cinema.openURLHTTPSOnly", "Only https:// stream URLs are allowed."))
				return
			}
			if state.IsXiaoyuzhouEpisodeURL(raw) {
				mw.ResolveAndPlayXiaoyuzhou(raw)
				return
			}
			exe := extplugin.LocateYtDlpExecutable()
			if exe == "" || !mw.App.Prefs.IsPluginEnabled(YtDlpPluginID) {
				mw.PlayInCinema(raw, "", "", 0)
				return
			}
			mw.ShowToast(state.Tr("inspector.channelLoading", "Resolving stream…"))
			go func() {
				ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
				defer cancel()
				res, err := extplugin.ResolveURL(ctx, exe, raw, 1080)
				mw.App.dispatchUI(func() {
					if err != nil || res == nil || res.StreamURL == "" {
						mw.PlayInCinema(raw, "", "", 0)
						return
					}
					mw.PlayInCinema(res.StreamURL, res.Title, "", 0)
				})
			}()
		}
		dlg.ConnectResponse(&mw.onStreamURLResp)
		mw.streamURLDlg = dlg
	}
	mw.streamURLEnt.SetText("")
	mw.streamURLDlg.Present(&mw.Win.Widget)
}

func (mw *MainWindow) handleSidebarContextAction(action string, it sidebarItem) {
	switch action {
	case "pin":
		if mw.App.ChannelsState != nil && it.pluginID != "" {
			_ = mw.App.ChannelsState.SetChannelPinned(it.pluginID, !it.isPinned)
			mw.RebuildSidebar()
		}
	case "open-browser":
		if it.homeURL != "" {
			launcher := gtk.NewUriLauncher(it.homeURL)
			cb, token := registerAsyncCallback(func(resPtr uintptr) {
				_, _ = launcher.LaunchFinish(wrapAsyncResult(resPtr))
			})
			launcher.Launch(&mw.Win.Window, nil, cb, token)
		}
	case "copy-link":
		if it.homeURL != "" {
			mw.CopyTextToClipboard(it.homeURL)
			mw.ShowToast(state.Tr("action.copied", "Copied link"))
		}
	case "mute":
		mw.handleSidebarInlineMute(it)
	case "send-wall":
		if it.homeURL != "" && mw.VideoWall != nil {
			mw.VideoWall.AddTile(it.homeURL, it.label)
			mw.ShowToast(trFmt("wall.sentToWallFormat", "Sent %s to Video Wall", it.label))
		}
	case "sign-out":
		if it.route.Kind == "channel" && mw.WebChannel != nil {
			mw.Navigate(it.route)
			mw.WebChannel.ConfirmClearChannelSession()
		}
	}
}

func (mw *MainWindow) handleSidebarInlineMute(it sidebarItem) {
	if it.route.Kind == "channel" && it.pluginID != "" {
		nextMuted := !it.isMuted
		_ = mw.App.Prefs.Update(func(p *models.Preferences) {
			p.MutedChannelIDs = slices.DeleteFunc(p.MutedChannelIDs, func(id string) bool { return id == it.pluginID })
			if nextMuted {
				p.MutedChannelIDs = append(p.MutedChannelIDs, it.pluginID)
			}
		})
		if mw.WebChannel != nil && mw.WebChannel.activeChannelID == it.pluginID {
			mw.WebChannel.SetBackgroundPaused(false, nextMuted)
		}
		mw.RebuildSidebar()
		return
	}
	if it.route.Kind == "videowall" && mw.VideoWall != nil {
		if it.isMuted {
			mw.VideoWall.SetPaused(false)
		} else {
			mw.VideoWall.MuteAll()
		}
		mw.RebuildSidebar()
		return
	}
	if mw.Cinema != nil {
		mw.Cinema.ToggleMute()
		mw.RebuildSidebar()
	}
}

func (mw *MainWindow) CopyTextToClipboard(text string) {
	if disp := gdk.DisplayGetDefault(); disp != nil {
		if cb := disp.GetClipboard(); cb != nil {
			cb.SetText(text)
		}
	}
}

func (mw *MainWindow) RebuildSidebar() {
	snap := mw.App.Prefs.Snapshot()
	unplayed := 0
	if mw.App.Podcasts != nil {
		for _, sh := range mw.App.Podcasts.Shows() {
			for _, ep := range sh.Episodes {
				if !slices.Contains(snap.PlayedPodcastEpisodeIDs, ep.ID) {
					unplayed++
				}
			}
		}
	}
	recCount := 0
	if mw.App.History != nil {
		recCount = len(mw.App.History.Entries())
	}
	localCount := 0
	if mw.LocalMedia != nil {
		localCount = len(mw.LocalMedia.allItems)
	}
	npActive := false
	npTitle := ""
	npMuted := false
	audioKind := mw.activeMediaStage
	audioChID := ""
	if mw.Cinema != nil && mw.Cinema.activeURI != "" {
		npActive = true
		npTitle = mw.Cinema.activeTitle
		npMuted = mw.Cinema.IsMuted()
		audioKind = "cinema"
	} else if mw.VideoWall != nil && mw.VideoWall.activeTileID != "" && !mw.VideoWall.wallPaused {
		npActive = true
		npTitle = mw.VideoWall.ActiveTileTitle()
		audioKind = "videowall"
	} else if mw.WebChannel != nil && mw.WebChannel.activeChannel != nil && mw.activeRoute.Kind == "channel" {
		npActive = true
		npTitle = mw.WebChannel.activeChannel.Name()
		npMuted = mw.WebChannel.backgroundMuted
		audioKind = "channel"
		audioChID = mw.WebChannel.activeChannel.Slug
	}
	opts := SidebarFilterOptions{
		MasterEnabled:        true,
		MutedIDs:             snap.MutedChannelIDs,
		IsVisible:            mw.App.IsChannelVisible,
		IsSecret:             mw.App.IsChannelSecret,
		SecretRevealed:       mw.App.SecretRevealed,
		RecentlyCount:        recCount,
		LocalMediaCount:      localCount,
		UnplayedPodcasts:     unplayed,
		NowPlayingActive:     npActive,
		NowPlayingTitle:      npTitle,
		NowPlayingMuted:      npMuted,
		ActiveAudioKind:      audioKind,
		ActiveAudioChannelID: audioChID,
	}
	channels := mw.App.Catalog.Channels
	if mw.App.ChannelsState != nil {
		st := mw.App.ChannelsState.Snapshot()
		opts.MasterEnabled = st.MasterEnabled
		opts.PinnedIDs = st.PinnedIDs
		channels = mw.App.Catalog.OrderedChannels(st.ChannelOrder)
	}
	mw.Sidebar.RebuildWithOptions(channels, opts)
	mw.Sidebar.SelectRoute(mw.activeRoute)
}

func (mw *MainWindow) UpdateHeaderRatings(res *state.TitleRatingsResult) {
	mw.activeRatings = res
	mw.RefreshHeaderRatingsVisibility()
}

func (mw *MainWindow) RefreshHeaderRatingsVisibility() {
	if mw.imdbPillBtn == nil || mw.doubanPillBtn == nil {
		return
	}
	res := mw.activeRatings
	showCtx := mw.activeRoute.Kind == "channel" || mw.activeRoute.Kind == "cinema"
	if res == nil || !showCtx {
		mw.imdbPillBtn.SetVisible(false)
		mw.doubanPillBtn.SetVisible(false)
		return
	}
	if res.IMDbScore != nil || res.IMDbID != "" {
		txt := state.Tr("ratings.imdbShort", "IMDb")
		if res.IMDbScore != nil {
			txt = fmt.Sprintf("%.1f", *res.IMDbScore)
		}
		mw.imdbPillLbl.SetText(txt)
		imdbTip := formatVotesTooltip(state.Tr("ratings.imdbShort", "IMDb"), res.IMDbScore, res.IMDbVotes, state.Tr("ratings.openInIMDbChannel", "Open in IMDb channel"))
		mw.imdbPillBtn.SetTooltipText(imdbTip)
		setA11yLabel(mw.imdbPillBtn, imdbTip)
		mw.imdbPillBtn.SetVisible(true)
	} else {
		mw.imdbPillBtn.SetVisible(false)
	}

	showDouban := mw.App.Prefs.Snapshot().ShowDoubanInToolbar
	if showDouban && (res.DoubanScore != nil || res.DoubanSearchURL != "") {
		txt := state.Tr("ratings.doubanShort", "Douban")
		if res.DoubanScore != nil {
			txt = fmt.Sprintf("%.1f", *res.DoubanScore)
		}
		mw.doubanPillLbl.SetText(txt)
		tip := formatVotesTooltip(state.Tr("ratings.doubanShort", "Douban"), res.DoubanScore, res.DoubanVotes, state.Tr("ratings.openOnDouban", "Open on Douban"))
		if res.DoubanBlocked {
			tip = state.Tr("ratings.doubanCooldownTooltip", "Douban cooling down (6h breaker) — Open search")
		}
		mw.doubanPillBtn.SetTooltipText(tip)
		setA11yLabel(mw.doubanPillBtn, tip)
		mw.doubanPillBtn.SetVisible(true)
	} else {
		mw.doubanPillBtn.SetVisible(false)
	}
}

func (mw *MainWindow) OpenActiveIMDb() {
	if mw.activeRatings == nil {
		return
	}
	target := state.IMDbTitleURL(mw.activeRatings.IMDbID)
	if target == "" {
		target = state.IMDbSearchURL(mw.activeRatings.Title)
	}
	if ch := mw.App.Catalog.FindBySlug("imdb"); ch != nil && mw.App.IsChannelVisible(ch.PluginID()) {
		mw.OpenChannelAtURL("imdb", target)
		return
	}
	launcher := gtk.NewUriLauncher(target)
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		_, _ = launcher.LaunchFinish(wrapAsyncResult(resPtr))
	})
	launcher.Launch(&mw.Win.Window, nil, cb, token)
}

func (mw *MainWindow) OpenActiveDouban() {
	if mw.activeRatings == nil {
		return
	}
	target := ""
	if mw.activeRatings.DoubanID != "" {
		target = "https://movie.douban.com/subject/" + mw.activeRatings.DoubanID + "/"
	} else if mw.activeRatings.DoubanSearchURL != "" {
		target = mw.activeRatings.DoubanSearchURL
	}
	if target == "" {
		return
	}
	launcher := gtk.NewUriLauncher(target)
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		_, _ = launcher.LaunchFinish(wrapAsyncResult(resPtr))
	})
	launcher.Launch(&mw.Win.Window, nil, cb, token)
}

func baseNameOrFull(p string) string {
	b := filepath.Base(p)
	if b == "" || b == "." || b == "/" {
		return p
	}
	return b
}
