package ui

import (
	"path/filepath"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gio"
	"codeberg.org/puregotk/puregotk/v4/gtk"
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

	RecentlyEnjoyed *RecentlyEnjoyedView
	Cinema          *CinemaView
	LocalMedia      *LocalMediaView
	Podcasts        *PodcastsView
	VideoWall       *VideoWallView
	WebChannel      *WebChannelView

	prefsDlg          *PreferencesDialogHolder
	confirmDlg        *adw.AlertDialog
	confirmAction     func()
	onConfirmResponse func(adw.AlertDialog, string)

	activeRoute       models.Route
	activeMediaStage  string
	narrowMode        bool
	sidebarHiddenWide bool

	// Keep signal callbacks alive for the window lifetime (purego maxCB safety).
	onBreakpointApply   func(adw.Breakpoint)
	onBreakpointUnapply func(adw.Breakpoint)
	onSidebarToggle     func(gtk.Button)
	onOpenPrefs         func(gtk.Button)
	onOpenFile          func(gtk.Button)
	onMigDismiss        func(adw.Banner)
	onKeyPressed        func(gtk.EventControllerKey, uint32, uint32, gdk.ModifierType) bool
}

func NewMainWindow(appCtrl *AppController) *MainWindow {
	mw := &MainWindow{
		App:              appCtrl,
		activeRoute:      models.Route{Kind: "recently-enjoyed"},
		activeMediaStage: "cinema",
	}

	win := adw.NewApplicationWindow(&appCtrl.AdwApp.Application)
	win.SetTitle("Scena")
	win.SetDefaultSize(WindowDefaultWidth, WindowDefaultHeight)
	win.SetSizeRequest(WindowMinWidth, WindowMinHeight)
	mw.Win = win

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
	sidebarTitle := adw.NewWindowTitle("Scena", state.Tr("nav.library", "Media Theater"))
	sidebarHeader.SetTitleWidget(&sidebarTitle.Widget)

	menu := gio.NewMenu()
	menu.Append(state.Tr("action.openFile", "Open Media File…"), "win.open-file")
	menu.Append(state.Tr("action.closeMedia", "Close Media"), "win.close-media")
	menu.Append(state.Tr("nav.settings", "Preferences"), "app.preferences")
	menu.Append("Quit Scena", "app.quit")
	menuBtn := gtk.NewMenuButton()
	menuBtn.SetIconName("open-menu-symbolic")
	menuBtn.SetTooltipText("Main menu")
	menuBtn.SetMenuModel(&menu.MenuModel)
	menuBtn.SetPrimary(true)
	sidebarHeader.PackEnd(&menuBtn.Widget)
	sidebarTV.AddTopBar(&sidebarHeader.Widget)

	mw.Sidebar = NewSidebarView(
		appCtrl.Catalog.Channels,
		appCtrl.Prefs.IsChannelEnabled,
		func(route models.Route) {
			mw.Navigate(route)
			if mw.SplitView.GetCollapsed() {
				mw.SplitView.SetShowContent(true)
			}
		},
	)
	sidebarTV.SetContent(&mw.Sidebar.Root.Widget)
	sidebarPage := adw.NewNavigationPage(&sidebarTV.Widget, "Scena")
	split.SetSidebar(sidebarPage)

	// Content pane.
	contentTV := adw.NewToolbarView()
	contentHeader := adw.NewHeaderBar()
	mw.ContentTitle = adw.NewWindowTitle(state.Tr("nav.recentlyWatched", "Recently Enjoyed"), "Cross-channel library")
	contentHeader.SetTitleWidget(&mw.ContentTitle.Widget)

	sidebarToggle := gtk.NewButtonFromIconName("sidebar-show-symbolic")
	sidebarToggle.SetTooltipText("Toggle navigation sidebar")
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

	openFileBtn := gtk.NewButtonFromIconName("document-open-symbolic")
	openFileBtn.SetTooltipText(state.Tr("action.openFile", "Open local media file"))
	mw.onOpenFile = func(_ gtk.Button) {
		mw.PromptOpenMediaFile()
	}
	openFileBtn.ConnectClicked(&mw.onOpenFile)
	contentHeader.PackEnd(&openFileBtn.Widget)

	prefsBtn := gtk.NewButtonFromIconName("emblem-system-symbolic")
	prefsBtn.SetTooltipText(state.Tr("nav.settings", "Preferences") + " (Ctrl+,)")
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
		mw.Banner.SetTitle("Rust core unavailable (fail-closed): " + errText)
		mw.Banner.SetRevealed(true)
	} else if pErr := appCtrl.Prefs.CorruptError(); pErr != "" {
		mw.Banner.SetTitle(pErr)
		mw.Banner.SetRevealed(true)
	}

	// Honest one-time Unified Shared Profile migration notice when legacy per-channel UUID dirs exist (§6).
	mw.MigBanner = adw.NewBanner("Shared Default profile enabled for SSO.")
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
	stack.SetTransitionType(gtk.StackTransitionTypeCrossfadeValue)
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

	// Window-level keyboard handler: Space ALWAYS controls playback in Cinema, NEVER toggles sidebar.
	keyCtrl := gtk.NewEventControllerKey()
	mw.onKeyPressed = func(_ gtk.EventControllerKey, keyval uint32, _ uint32, _ gdk.ModifierType) bool {
		if mw.activeRoute.Kind == "cinema" && keyval == uint32(gdk.KEY_space) {
			mw.Cinema.TogglePlayPause()
			return true
		}
		if keyval == uint32(gdk.KEY_Escape) && win.IsFullscreen() {
			win.Unfullscreen()
			return true
		}
		return false
	}
	keyCtrl.ConnectKeyPressed(&mw.onKeyPressed)
	win.AddController(&keyCtrl.EventController)

	mw.Sidebar.SelectRoute(mw.activeRoute)
	mw.ContentStack.SetVisibleChildName("recently-enjoyed")
	return mw
}

func (mw *MainWindow) ShowToast(msg string) {
	t := adw.NewToast(msg)
	t.SetTimeout(4)
	mw.ToastOverlay.AddToast(t)
}

func (mw *MainWindow) applyAudioExclusion(destKind string) {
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
		mw.WebChannel.SetBackgroundPaused(false, false)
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
		mw.ContentTitle.SetSubtitle("Cross-channel library")
		mw.RecentlyEnjoyed.Refresh()
		mw.ContentStack.SetVisibleChildName("recently-enjoyed")
	case "cinema":
		mw.applyAudioExclusion("cinema")
		mw.ContentTitle.SetTitle(state.Tr("nav.nowPlaying", "Cinema Player"))
		mw.ContentTitle.SetSubtitle("libmpv · hwdec=auto-safe")
		mw.ContentStack.SetVisibleChildName("cinema")
	case "local-media":
		mw.applyAudioExclusion("local-media")
		mw.ContentTitle.SetTitle(state.Tr("nav.localMedia", "Local Media"))
		mw.ContentTitle.SetSubtitle("Rust filename & NFO parser")
		mw.LocalMedia.Refresh()
		mw.ContentStack.SetVisibleChildName("local-media")
	case "podcasts":
		mw.applyAudioExclusion("podcasts")
		mw.ContentTitle.SetTitle(state.Tr("nav.podcasts", "Podcasts"))
		mw.ContentTitle.SetSubtitle("RSS · Atom · OPML")
		mw.Podcasts.Refresh()
		mw.ContentStack.SetVisibleChildName("podcasts")
	case "videowall":
		mw.applyAudioExclusion("videowall")
		mw.ContentTitle.SetTitle("Video Wall")
		mw.ContentTitle.SetSubtitle("Single active-audio tile switching")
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
			mw.ShowToast("Channel not found: " + route.ChannelID)
			return
		}
		if !mw.App.Prefs.IsChannelEnabled(ch.PluginID()) {
			mw.ShowToast(ch.Name() + " is disabled — enable it in Preferences.")
			return
		}
		mw.applyAudioExclusion("channel")
		mw.ContentTitle.SetTitle(ch.Name())
		sub := "CEF WebChannel"
		if ch.DrmProtected {
			sub = "DRM Channel · Runtime Widevine L3"
		}
		mw.ContentTitle.SetSubtitle(sub)
		mw.WebChannel.OpenChannel(*ch, "")
		mw.ContentStack.SetVisibleChildName("webchannel")
	}
	if mw.narrowMode {
		mw.SplitView.SetShowContent(true)
	}
	mw.Sidebar.SelectRoute(route)
}

func (mw *MainWindow) OpenChannelAtURL(slugOrID, targetURL string) {
	ch := mw.App.Catalog.FindBySlug(slugOrID)
	if ch == nil {
		ch = mw.App.Catalog.FindByPluginID(slugOrID)
	}
	if ch == nil {
		mw.ShowToast("Channel not found: " + slugOrID)
		return
	}
	mw.applyAudioExclusion("channel")
	mw.activeRoute = models.Route{Kind: "channel", ChannelID: ch.Slug}
	mw.ContentTitle.SetTitle(ch.Name())
	sub := "CEF WebChannel"
	if ch.DrmProtected {
		sub = "DRM Channel · Runtime Widevine L3"
	}
	mw.ContentTitle.SetSubtitle(sub)
	mw.WebChannel.OpenChannel(*ch, targetURL)
	mw.ContentStack.SetVisibleChildName("webchannel")
	if mw.narrowMode {
		mw.SplitView.SetShowContent(true)
	}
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
	mw.prefsDlg.Dialog.Present(&mw.Win.Widget)
}

// ConfirmDestructive reuses a SINGLE AdwAlertDialog instance across the window lifetime (zero purego leak).
func (mw *MainWindow) ConfirmDestructive(heading, body, confirmLabel string, onConfirm func()) {
	if mw.confirmDlg == nil {
		dlg := adw.NewAlertDialog(heading, body)
		dlg.AddResponse("cancel", "Cancel")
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

func (mw *MainWindow) RebuildSidebar() {
	mw.Sidebar.Rebuild(mw.App.Catalog.Channels, mw.App.Prefs.IsChannelEnabled)
	mw.Sidebar.SelectRoute(mw.activeRoute)
}

func baseNameOrFull(p string) string {
	b := filepath.Base(p)
	if b == "" || b == "." || b == "/" {
		return p
	}
	return b
}
