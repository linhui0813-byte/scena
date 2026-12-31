package ui

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/cefclient"
	"github.com/xiaolai/scena/apps/linux/internal/extplugin"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

var (
	eqPresetIDs         = []string{"flat", "dialogue", "cinema", "music", "bassBoost", "trebleLift", "lateNight", "custom"}
	wallLayoutIDs       = []string{"1x2", "2x2", "2x3", "stageRail", "spotlight"}
	wallPacingPresetIDs = []string{"calm", "balanced", "energetic"}
	subFontFamilies     = []string{"Sans", "Serif", "Monospace", "Noto Sans CJK SC"}
	subWeights          = []int{400, 500, 700}
	subColors           = []string{"white", "yellow", "cyan", "amber"}
	subBackdrops        = []string{"pill", "soft", "outline", "none"}
)

type prefEQBandSlot struct {
	scale     *gtk.Scale
	dbLbl     *gtk.Label
	onChanged func(gtk.Range)
}

type channelPrefRow struct {
	pluginID      string
	name          string
	category      string
	hostsLower    string
	isCustom      bool
	row           *adw.ActionRow
	enabledSwitch *gtk.Switch
	enabledNotify notifySlot
	onConfigure   func(gtk.Button)
}

// PreferencesDialogHolder owns a SINGLE lazily-built AdwPreferencesDialog (6 pages:
// General, Playback, Channels, Plugins, Video Wall, Ratings) and all retained signal callbacks.
type PreferencesDialogHolder struct {
	Dialog         *adw.PreferencesDialog
	app            *AppController
	mw             *MainWindow
	suppressEvents bool
	pagesByName    map[string]*adw.PreferencesPage

	themeRow            *adw.ComboRow
	trayAnimRow         *adw.ComboRow
	closeToTrayRow      *adw.SwitchRow
	autoCheckUpdatesRow *adw.SwitchRow
	pauseHistoryRow     *adw.SwitchRow
	clearHistoryRow     *adw.ActionRow
	addHiddenFolderRow  *adw.ActionRow
	hiddenFolderRowsBox *gtk.ListBox
	hiddenFolderPaths   []string
	addFolderRow        *adw.ActionRow
	folderRowsBox       *gtk.ListBox
	folderPaths         []string
	wvSummaryRow        *adw.ActionRow
	wvRow               *adw.ActionRow
	autoNextRow         *adw.SwitchRow
	loopRow             *adw.SwitchRow
	speedRow            *adw.ComboRow
	eqEnableRow         *adw.SwitchRow
	eqPresetRow         *adw.ComboRow
	eqBands             [10]prefEQBandSlot
	audioDevRow         *adw.ComboRow
	audioDevNames       []string
	audioBoostScale     *gtk.Scale
	audioBoostLbl       *gtk.Label
	audioDelayLbl       *gtk.Label
	subFontRow          *adw.ComboRow
	subWeightRow        *adw.ComboRow
	subColorRow         *adw.ComboRow
	subBackdropRow      *adw.ComboRow
	subScaleRow         *adw.ComboRow
	subPosScale         *gtk.Scale
	subPosLbl           *gtk.Label
	subMarginScale      *gtk.Scale
	subMarginLbl        *gtk.Label
	sub2TopRow          *adw.SwitchRow
	screenshotSubsRow   *adw.SwitchRow
	masterChanRow       *adw.SwitchRow
	masterBanner        *adw.ActionRow
	chanSearch          *gtk.SearchEntry
	chanCatDrop         *gtk.DropDown
	chanFilterCat       string
	chanFilterQuery     string
	clearSecExitRow     *adw.SwitchRow
	preferDarkWebRow    *adw.SwitchRow
	extraHostsBox       *gtk.ListBox
	extraHostItems      [][2]string
	chanFilterGrp       *adw.PreferencesGroup
	chanListBox         *gtk.ListBox
	channelRowCache     map[string]*channelPrefRow
	channelRows         []*channelPrefRow
	chanCfgDlg          *channelConfigDialog
	wallLayoutRow       *adw.ComboRow
	heatDirectorRow     *adw.SwitchRow
	wallPacingRow       *adw.ComboRow
	wallMinHoldScale    *gtk.Scale
	wallMinHoldLbl      *gtk.Label
	wallMaxHoldScale    *gtk.Scale
	wallMaxHoldLbl      *gtk.Label
	wallCooldownScale   *gtk.Scale
	wallCooldownLbl     *gtk.Label
	wallPreCueRow       *adw.SwitchRow
	wallCrossfadeRow    *adw.SwitchRow
	wallFavDirRow       *adw.ActionRow
	wallFavSummaryRow   *adw.ActionRow
	wallTasteRow        *adw.ActionRow
	wallFeedsBox        *gtk.ListBox
	wallFeedIDs         []string
	addFeedDlg          *adw.AlertDialog
	addFeedNameEnt      *gtk.Entry
	addFeedQueryEnt     *gtk.Entry
	addFeedModeDrop     *gtk.DropDown
	addFeedSchedEnt     *gtk.Entry
	doubanRow           *adw.SwitchRow
	showDoubanBarRow   *adw.SwitchRow
	imdbAutoRow        *adw.SwitchRow
	tmdbKeyRow         *adw.PasswordEntryRow
	tmdbLangRow        *adw.ComboRow
	tmdbRegionRow      *adw.ComboRow
	doubanEndpointRow  *adw.EntryRow
	doubanTokenRow     *adw.PasswordEntryRow
	doubanBreakerRow   *adw.ActionRow
	imdbStatusRow      *adw.ActionRow
	cacheStatusRow     *adw.ActionRow

	addChanDlg     *adw.AlertDialog
	addChanNameEnt *gtk.Entry
	addChanURLEnt  *gtk.Entry
	addChanSecChk  *gtk.CheckButton

	themeNotify         notifySlot
	trayAnimNotify      notifySlot
	closeToTrayNotify   notifySlot
	autoCheckNotify     notifySlot
	pauseHistoryNotify  notifySlot
	autoNextNotify      notifySlot
	loopNotify          notifySlot
	speedNotify         notifySlot
	eqEnableNotify      notifySlot
	eqPresetNotify      notifySlot
	audioDevNotify      notifySlot
	subFontNotify       notifySlot
	subWeightNotify     notifySlot
	subColorNotify      notifySlot
	subBackdropNotify   notifySlot
	subScaleNotify      notifySlot
	sub2TopNotify       notifySlot
	screenshotSubNotify notifySlot
	masterChanNotify    notifySlot
	chanCatNotify       notifySlot
	clearSecExitNotify  notifySlot
	preferDarkWebNotify notifySlot
	wallLayoutNotify    notifySlot
	heatDirectorNotify  notifySlot
	wallPacingNotify    notifySlot
	wallPreCueNotify    notifySlot
	wallCrossfadeNotify notifySlot
	doubanNotify        notifySlot
	showDoubanNotify    notifySlot
	imdbAutoNotify      notifySlot
	tmdbLangNotify      notifySlot
	tmdbRegionNotify    notifySlot
	tmdbKeyNotify       notifySlot
	doubanEPNotify      notifySlot
	doubanTokNotify     notifySlot
	onTMDBKeyApply      func(adw.EntryRow)
	onDownloadIMDb      func(gtk.Button)
	onResetBreaker      func(gtk.Button)
	onAddFolder         func(gtk.Button)
	onClearHistory      func(gtk.Button)
	onAddHiddenFolder   func(gtk.Button)
	onHiddenFolderRem   func(gtk.ListBox, uintptr)
	onAudioBoost        func(gtk.Range)
	onAudioDelayMinus   func(gtk.Button)
	onAudioDelayPlus    func(gtk.Button)
	onSubPos            func(gtk.Range)
	onSubMargin         func(gtk.Range)
	onWallMinHold       func(gtk.Range)
	onWallMaxHold       func(gtk.Range)
	onWallCooldown      func(gtk.Range)
	onChooseFavDir      func(gtk.Button)
	onResetTaste        func(gtk.Button)
	onAddFeed           func(gtk.Button)
	onAddFeedResp       func(adw.AlertDialog, string)
	onFetchFeedsNow     func(gtk.Button)
	onFeedRowAct        func(gtk.ListBox, uintptr)
	onChooseWV         func(gtk.Button)
	onResetShared      func(gtk.Button)
	onAddChannel       func(gtk.Button)
	onAddChannelResp   func(adw.AlertDialog, string)
	onImportChannel    func(gtk.Button)
	onChanSearch       func(gtk.SearchEntry)
	onToggleSecret     func(gtk.Button)
	onImportIMDb       func(gtk.Button)
	onClearExpired     func(gtk.Button)
	onClearCache       func(gtk.Button)
	onFolderRemove     func(gtk.ListBox, uintptr)
	onExtraHostRevoke  func(gtk.ListBox, uintptr)
	onCheckUpdates     func(gtk.Button)
	onClosed           func(adw.Dialog)
	isOpen             bool
}

func NewPreferencesDialogHolder(appCtrl *AppController, mw *MainWindow) *PreferencesDialogHolder {
	h := &PreferencesDialogHolder{
		app:           appCtrl,
		mw:            mw,
		pagesByName:   map[string]*adw.PreferencesPage{},
		chanFilterCat: "all",
	}
	dlg := adw.NewPreferencesDialog()
	dlg.SetTitle(state.Tr("settings.title", "Preferences"))
	dlg.SetContentWidth(680)
	dlg.SetContentHeight(760)
	dlg.SetSearchEnabled(true)
	h.Dialog = dlg

	h.buildGeneralPage(dlg)
	h.buildPlaybackPage(dlg)
	h.buildChannelsPage(dlg)
	h.buildPluginsPage(dlg)
	h.buildVideoWallPage(dlg)
	h.buildRatingsPage(dlg)

	h.Refresh()
	h.onClosed = func(_ adw.Dialog) {
		h.isOpen = false
	}
	dlg.ConnectClosed(&h.onClosed)
	return h
}

func (h *PreferencesDialogHolder) IsOpen() bool {
	return h != nil && h.Dialog != nil && h.isOpen
}

func (h *PreferencesDialogHolder) ShowPage(name string) {
	if pg, ok := h.pagesByName[strings.ToLower(name)]; ok && pg != nil {
		h.Dialog.SetVisiblePage(pg)
	}
}

func escMarkup(s string) string {
	return strings.ReplaceAll(s, "&", "&amp;")
}

func (h *PreferencesDialogHolder) buildGeneralPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.general", "General"))
	page.SetIconName("preferences-system-symbolic")
	h.pagesByName["general"] = page

	appearGrp := adw.NewPreferencesGroup()
	appearGrp.SetTitle(state.Tr("settings.appearance", "Appearance"))
	appearGrp.SetDescription(state.Tr("settings.colorSchemeSubtitle", "Apply System, Light, or Dark Adwaita style immediately."))
	themeRow := adw.NewComboRow()
	themeRow.SetTitle(state.Tr("settings.colorScheme", "Color Scheme"))
	themeRow.SetModel(gtk.NewStringList([]string{
		state.Tr("settings.appearanceSystem", "System"),
		state.Tr("settings.appearanceLight", "Light"),
		state.Tr("settings.appearanceDark", "Dark"),
	}))
	setA11yLabel(themeRow, state.Tr("settings.colorScheme", "Color Scheme"))
	h.themeRow = themeRow
	h.themeNotify.watchUint(&themeRow.Object, themeRow.GetSelected, func(sel uint32) {
		if h.suppressEvents {
			return
		}
		mode := "system"
		switch sel {
		case 1:
			mode = "light"
		case 2:
			mode = "dark"
		}
		if err := h.app.Prefs.Update(func(p *models.Preferences) { p.Theme = mode }); err != nil {
			h.mw.ShowToast(state.Tr("settings.saveThemeFailedPrefix", "Failed to save theme: ") + err.Error())
			return
		}
		h.app.ApplyTheme(mode)
	})
	appearGrp.Add(&themeRow.Widget)

	trayAnimRow := adw.NewComboRow()
	trayAnimRow.SetTitle(state.Tr("settings.trayAnimationStyle", "Tray icon animation"))
	trayAnimRow.SetSubtitle(state.Tr("settings.trayAnimationStyleDescription", "Animate the tray icon while media is playing. The app icon stays static."))
	trayAnimRow.SetModel(gtk.NewStringList([]string{
		state.Tr("settings.trayAnimation.buildEcho", "Build & Echo"),
		state.Tr("settings.trayAnimation.depthShimmer", "Depth Shimmer"),
		state.Tr("settings.trayAnimation.off", "Off"),
	}))
	setA11yLabel(trayAnimRow, state.Tr("settings.trayAnimationStyle", "Tray icon animation"))
	h.trayAnimRow = trayAnimRow
	h.trayAnimNotify.watchUint(&trayAnimRow.Object, trayAnimRow.GetSelected, func(sel uint32) {
		if h.suppressEvents {
			return
		}
		style := "build_echo"
		switch sel {
		case 1:
			style = "depth_shimmer"
		case 2:
			style = "off"
		}
		if err := h.app.Prefs.SetTrayAnimationStyle(style); err != nil {
			h.mw.ShowToast(state.Tr("settings.saveTrayAnimFailedPrefix", "Failed to save tray icon animation setting: ") + err.Error())
			return
		}
		h.app.SNI.SetAnimationStyle(style)
	})
	appearGrp.Add(&trayAnimRow.Widget)

	closeToTrayRow := adw.NewSwitchRow()
	closeToTrayRow.SetTitle(state.Tr("settings.closeToTray", "Close window to system tray"))
	closeToTrayRow.SetSubtitle(state.Tr("settings.closeToTrayDesc", "Keep Scena running in the tray when closing the main window"))
	setA11yLabel(closeToTrayRow, state.Tr("settings.closeToTray", "Close window to system tray"))
	h.closeToTrayRow = closeToTrayRow
	h.closeToTrayNotify.watchBool(&closeToTrayRow.Object, closeToTrayRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.Update(func(p *models.Preferences) { p.CloseToTray = on }); err != nil {
			h.mw.ShowToast(state.Tr("settings.saveFailed", "Failed to save setting: ") + err.Error())
		}
	})
	appearGrp.Add(&closeToTrayRow.Widget)
	page.Add(appearGrp)

	libGrp := adw.NewPreferencesGroup()
	libGrp.SetTitle(state.Tr("settings.addLibraryFolder", "Library Folders"))
	libGrp.SetDescription(escMarkup(state.Tr("nav.rustFilenameParser", "Scanned asynchronously with Rust filename & NFO parsers.")))
	addFolderRow := adw.NewActionRow()
	addFolderRow.SetTitle(state.Tr("settings.addLibraryFolder", "Add Local Media Folder"))
	addBtn := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Folder…"))
	addBtn.AddCssClass("suggested-action")
	addBtn.SetValign(gtk.AlignCenterValue)
	setA11yLabel(addBtn, state.Tr("action.addFolder", "Add Folder"))
	h.onAddFolder = func(_ gtk.Button) {
		fd := gtk.NewFileDialog()
		fd.SetTitle(state.Tr("settings.addLibraryFolder", "Select Library Folder"))
		cb, token := registerAsyncCallback(func(resPtr uintptr) {
			f, err := fd.SelectFolderFinish(wrapAsyncResult(resPtr))
			if err != nil || f == nil {
				return
			}
			folder := f.GetPath()
			if folder == "" {
				return
			}
			if err := h.app.Prefs.Update(func(p *models.Preferences) {
				if !slices.Contains(p.LibraryFolders, folder) {
					p.LibraryFolders = append(p.LibraryFolders, folder)
				}
			}); err != nil {
				h.mw.ShowToast(state.Tr("settings.saveLibraryFolderFailedPrefix", "Failed to save library folder: ") + err.Error())
				return
			}
			h.Refresh()
			h.mw.LocalMedia.Refresh()
		})
		fd.SelectFolder(&h.mw.Win.Window, nil, cb, token)
	}
	addBtn.ConnectClicked(&h.onAddFolder)
	addFolderRow.AddSuffix(&addBtn.Widget)
	libGrp.Add(&addFolderRow.Widget)
	h.addFolderRow = addFolderRow

	folderRowsBox := gtk.NewListBox()
	folderRowsBox.AddCssClass("boxed-list")
	folderRowsBox.SetSelectionMode(gtk.SelectionNoneValue)
	folderRowsBox.SetActivateOnSingleClick(true)
	h.onFolderRemove = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(h.folderPaths) {
			return
		}
		target := h.folderPaths[idx]
		h.mw.ConfirmDestructive(
			state.Tr("library.removeSource", "Remove Source?"),
			state.Tr("library.removeFolderMessage", "Files on disk are not deleted."),
			state.Tr("library.removeSource", "Remove"),
			func() {
				if err := h.app.Prefs.RemoveLibraryFolder(target); err != nil {
					h.mw.ShowToast(state.Tr("settings.removeFolderFailedPrefix", "Failed to remove folder: ") + err.Error())
					return
				}
				h.Refresh()
				h.mw.LocalMedia.Refresh()
			},
		)
	}
	folderRowsBox.ConnectRowActivated(&h.onFolderRemove)
	libGrp.Add(&folderRowsBox.Widget)
	h.folderRowsBox = folderRowsBox
	page.Add(libGrp)

	// Watch History & Privacy group (P20).
	privacyGrp := adw.NewPreferencesGroup()
	privacyGrp.SetTitle(state.Tr("settings.historyPrivacy", "Watch History & Privacy"))

	pauseHistRow := adw.NewSwitchRow()
	pauseHistRow.SetTitle(state.Tr("settings.pauseHistory", "Pause Watch History"))
	setA11yLabel(pauseHistRow, state.Tr("settings.pauseHistory", "Pause Watch History"))
	h.pauseHistoryRow = pauseHistRow
	h.pauseHistoryNotify.watchBool(&pauseHistRow.Object, pauseHistRow.GetActive, func(on bool) {
		if h.suppressEvents || h.app.History == nil {
			return
		}
		if err := h.app.History.SetPaused(on); err != nil {
			h.mw.ShowToast(state.Tr("settings.saveFailed", "Failed to save setting: ") + err.Error())
		}
	})
	privacyGrp.Add(&pauseHistRow.Widget)

	clearHistRow := adw.NewActionRow()
	clearHistRow.SetTitle(state.Tr("settings.clearHistory", "Clear Recently Watched…"))
	clearHistBtn := gtk.NewButtonWithLabel(state.Tr("settings.clearHistoryAction", "Clear History"))
	clearHistBtn.AddCssClass("destructive-action")
	clearHistBtn.SetValign(gtk.AlignCenterValue)
	setA11yLabel(clearHistBtn, state.Tr("settings.clearHistoryAction", "Clear History"))
	h.onClearHistory = func(_ gtk.Button) {
		if h.app.History == nil {
			return
		}
		h.mw.ConfirmDestructive(
			state.Tr("settings.clearHistoryConfirmTitle", "Clear Watch History?"),
			state.Tr("settings.clearHistoryConfirmMessage", "This removes all recently watched entries from local history."),
			state.Tr("settings.clearHistoryAction", "Clear History"),
			func() {
				if err := h.app.History.Clear(); err != nil {
					h.mw.ShowToast(err.Error())
					return
				}
				h.mw.RecentlyEnjoyed.Refresh()
				h.app.SyncSNIRecents()
				h.Refresh()
			},
		)
	}
	clearHistBtn.ConnectClicked(&h.onClearHistory)
	clearHistRow.AddSuffix(&clearHistBtn.Widget)
	h.clearHistoryRow = clearHistRow
	privacyGrp.Add(&clearHistRow.Widget)

	addHiddenRow := adw.NewActionRow()
	addHiddenRow.SetTitle(state.Tr("settings.hiddenFolders", "Hidden Folders"))
	addHiddenBtn := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Folder…"))
	addHiddenBtn.SetValign(gtk.AlignCenterValue)
	setA11yLabel(addHiddenBtn, state.Tr("settings.hiddenFolders", "Hidden Folders"))
	h.onAddHiddenFolder = func(_ gtk.Button) {
		if h.app.History == nil {
			return
		}
		fd := gtk.NewFileDialog()
		fd.SetTitle(state.Tr("settings.hiddenFolders", "Select Hidden Folder"))
		cb, token := registerAsyncCallback(func(resPtr uintptr) {
			f, err := fd.SelectFolderFinish(wrapAsyncResult(resPtr))
			if err != nil || f == nil {
				return
			}
			folder := f.GetPath()
			if folder == "" {
				return
			}
			if err := h.app.History.AddHiddenFolder(folder); err != nil {
				h.mw.ShowToast(err.Error())
				return
			}
			h.Refresh()
			h.mw.RecentlyEnjoyed.Refresh()
		})
		fd.SelectFolder(&h.mw.Win.Window, nil, cb, token)
	}
	addHiddenBtn.ConnectClicked(&h.onAddHiddenFolder)
	addHiddenRow.AddSuffix(&addHiddenBtn.Widget)
	privacyGrp.Add(&addHiddenRow.Widget)
	h.addHiddenFolderRow = addHiddenRow

	hiddenBox := gtk.NewListBox()
	hiddenBox.AddCssClass("boxed-list")
	hiddenBox.SetSelectionMode(gtk.SelectionNoneValue)
	hiddenBox.SetActivateOnSingleClick(true)
	h.onHiddenFolderRem = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 || h.app.History == nil {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(h.hiddenFolderPaths) {
			return
		}
		target := h.hiddenFolderPaths[idx]
		h.mw.ConfirmDestructive(
			state.Tr("library.removeSource", "Remove Hidden Folder?"),
			target,
			state.Tr("library.removeSource", "Remove"),
			func() {
				if err := h.app.History.RemoveHiddenFolder(target); err != nil {
					h.mw.ShowToast(err.Error())
					return
				}
				h.Refresh()
				h.mw.RecentlyEnjoyed.Refresh()
			},
		)
	}
	hiddenBox.ConnectRowActivated(&h.onHiddenFolderRem)
	privacyGrp.Add(&hiddenBox.Widget)
	h.hiddenFolderRowsBox = hiddenBox
	page.Add(privacyGrp)

	wvSummaryGrp := adw.NewPreferencesGroup()
	wvSummaryGrp.SetTitle(state.Tr("settings.drmRuntimeStatus", "DRM Runtime Status"))
	wvSummaryRow := adw.NewActionRow()
	h.wvSummaryRow = wvSummaryRow
	wvSummaryGrp.Add(&wvSummaryRow.Widget)
	page.Add(wvSummaryGrp)

	updatesGrp := adw.NewPreferencesGroup()
	updatesGrp.SetTitle(state.Tr("updates.sectionTitle", "Software Updates"))
	autoUpdatesRow := adw.NewSwitchRow()
	autoUpdatesRow.SetTitle(state.Tr("settings.autoCheckUpdates", "Automatically check for updates"))
	autoUpdatesRow.SetSubtitle(state.Tr("settings.autoCheckUpdatesDesc", "Check GitHub Releases once a day in the background."))
	setA11yLabel(autoUpdatesRow, state.Tr("settings.autoCheckUpdates", "Automatically check for updates"))
	h.autoCheckUpdatesRow = autoUpdatesRow
	h.autoCheckNotify.watchBool(&autoUpdatesRow.Object, autoUpdatesRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.Update(func(p *models.Preferences) {
			v := on
			p.AutoCheckUpdates = &v
		}); err != nil {
			h.mw.ShowToast(state.Tr("settings.saveFailed", "Failed to save setting: ") + err.Error())
		}
	})
	updatesGrp.Add(&autoUpdatesRow.Widget)

	updatesRow := adw.NewActionRow()
	updatesRow.SetTitle(state.Tr("app.name", "Scena"))
	updatesRow.SetSubtitle(AppVersion)
	checkUpdatesBtn := gtk.NewButtonWithLabel(state.Tr("updates.checkForUpdates", "Check for Updates…"))
	checkUpdatesBtn.SetValign(gtk.AlignCenterValue)
	setA11yLabel(checkUpdatesBtn, state.Tr("updates.checkForUpdates", "Check for Updates…"))
	h.onCheckUpdates = func(_ gtk.Button) {
		h.mw.checkForUpdates(true)
	}
	checkUpdatesBtn.ConnectClicked(&h.onCheckUpdates)
	updatesRow.AddSuffix(&checkUpdatesBtn.Widget)
	updatesGrp.Add(&updatesRow.Widget)
	page.Add(updatesGrp)

	dlg.Add(page)
}

func (h *PreferencesDialogHolder) buildPlaybackPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.playback", "Playback"))
	page.SetIconName("media-playback-start-symbolic")
	h.pagesByName["playback"] = page

	playGrp := adw.NewPreferencesGroup()
	playGrp.SetTitle(state.Tr("nav.nowPlaying", "Cinema Player"))

	autoNextRow := adw.NewSwitchRow()
	autoNextRow.SetTitle(state.Tr("settings.autoNextEpisode", "Auto-Next Episode"))
	autoNextRow.SetSubtitle(state.Tr("settings.autoNextEpisodeDesc", "Advance automatically when an episode finishes"))
	setA11yLabel(autoNextRow, state.Tr("settings.autoNextEpisode", "Auto-Next Episode"))
	h.autoNextRow = autoNextRow
	h.autoNextNotify.watchBool(&autoNextRow.Object, autoNextRow.GetActive, func(v bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.Update(func(p *models.Preferences) { p.AutoNextEpisode = v }); err != nil {
			h.mw.ShowToast(state.Tr("settings.saveAutoNextFailedPrefix", "Failed to save auto-next: ") + err.Error())
		}
	})
	playGrp.Add(&autoNextRow.Widget)

	loopRow := adw.NewSwitchRow()
	loopRow.SetTitle(state.Tr("action.loop", "Loop Active Media"))
	setA11yLabel(loopRow, state.Tr("action.loop", "Loop Active Media"))
	h.loopRow = loopRow
	h.loopNotify.watchBool(&loopRow.Object, loopRow.GetActive, func(v bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.Update(func(p *models.Preferences) { p.LoopEnabled = v }); err != nil {
			h.mw.ShowToast(state.Tr("settings.saveLoopFailedPrefix", "Failed to save loop setting: ") + err.Error())
			return
		}
		h.mw.Cinema.SetLoop(v)
	})
	playGrp.Add(&loopRow.Widget)

	speeds := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
	speedRow := adw.NewComboRow()
	speedRow.SetTitle(state.Tr("settings.defaults", "Default Playback Speed"))
	speedRow.SetModel(gtk.NewStringList([]string{"0.75x", "1.0x", "1.25x", "1.5x", "2.0x"}))
	setA11yLabel(speedRow, state.Tr("settings.defaults", "Default Playback Speed"))
	h.speedRow = speedRow
	h.speedNotify.watchUint(&speedRow.Object, speedRow.GetSelected, func(sel uint32) {
		if h.suppressEvents {
			return
		}
		idx := int(sel)
		if idx >= 0 && idx < len(speeds) {
			sp := speeds[idx]
			if err := h.app.Prefs.Update(func(p *models.Preferences) { p.PlaybackSpeed = sp }); err != nil {
				h.mw.ShowToast(state.Tr("settings.saveSpeedFailedPrefix", "Failed to save playback speed: ") + err.Error())
				return
			}
			h.mw.Cinema.SetSpeed(sp)
		}
	})
	playGrp.Add(&speedRow.Widget)
	page.Add(playGrp)

	dspGrp := adw.NewPreferencesGroup()
	dspGrp.SetTitle(escMarkup(state.Tr("audio.dspSection", "Audio DSP & 10-Band EQ")))

	audioDevRow := adw.NewComboRow()
	audioDevRow.SetTitle(state.Tr("audio.outputDevice", "Output Device"))
	audioDevRow.SetModel(gtk.NewStringList([]string{state.Tr("audio.outputSystemDefault", "Auto (System Default)")}))
	setA11yLabel(audioDevRow, state.Tr("audio.outputDevice", "Output Device"))
	h.audioDevRow = audioDevRow
	h.audioDevNames = []string{"auto"}
	h.audioDevNotify.watchUint(&audioDevRow.Object, audioDevRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(h.audioDevNames) {
			return
		}
		name := h.audioDevNames[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.AudioDevice = name })
		if h.mw.Cinema != nil && h.mw.Cinema.player != nil {
			h.mw.Cinema.player.SetAudioDevice(name)
		}
	})
	dspGrp.Add(&audioDevRow.Widget)

	boostRow := adw.NewActionRow()
	boostRow.SetTitle(state.Tr("audio.boostLabel", "Audio Boost"))
	boostBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	boostBox.SetValign(gtk.AlignCenterValue)
	boostScale := gtk.NewScaleWithRange(gtk.OrientationHorizontalValue, 100, 200, 5)
	boostScale.SetDrawValue(false)
	boostScale.SetSizeRequest(160, -1)
	boostScale.SetValue(100)
	boostLbl := gtk.NewLabel("100%")
	boostLbl.AddCssClass("numeric")
	boostLbl.AddCssClass("caption")
	boostLbl.SetWidthChars(5)
	h.audioBoostScale = boostScale
	h.audioBoostLbl = boostLbl
	h.onAudioBoost = func(r gtk.Range) {
		val := r.GetValue()
		h.audioBoostLbl.SetText(fmt.Sprintf("%.0f%%", val))
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.AudioBoostPct = val })
		h.mw.Cinema.ApplyAudioDSP()
	}
	boostScale.ConnectValueChanged(&h.onAudioBoost)
	boostBox.Append(&boostScale.Widget)
	boostBox.Append(&boostLbl.Widget)
	boostRow.AddSuffix(&boostBox.Widget)
	dspGrp.Add(&boostRow.Widget)

	delayRow := adw.NewActionRow()
	delayRow.SetTitle(state.Tr("audio.delay", "Audio Delay"))
	delayBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	delayBox.SetValign(gtk.AlignCenterValue)
	dMinus := gtk.NewButtonWithLabel("−50ms")
	dMinus.AddCssClass("flat")
	dLbl := gtk.NewLabel("0ms")
	dLbl.AddCssClass("numeric")
	dLbl.AddCssClass("caption")
	dLbl.SetWidthChars(7)
	dPlus := gtk.NewButtonWithLabel("+50ms")
	dPlus.AddCssClass("flat")
	h.audioDelayLbl = dLbl
	h.onAudioDelayMinus = func(_ gtk.Button) { h.adjustPrefAudioDelay(-50) }
	h.onAudioDelayPlus = func(_ gtk.Button) { h.adjustPrefAudioDelay(50) }
	dMinus.ConnectClicked(&h.onAudioDelayMinus)
	dPlus.ConnectClicked(&h.onAudioDelayPlus)
	delayBox.Append(&dMinus.Widget)
	delayBox.Append(&dLbl.Widget)
	delayBox.Append(&dPlus.Widget)
	delayRow.AddSuffix(&delayBox.Widget)
	dspGrp.Add(&delayRow.Widget)

	eqEnableRow := adw.NewSwitchRow()
	eqEnableRow.SetTitle(state.Tr("audio.eqEnable", "Enable Equalizer"))
	setA11yLabel(eqEnableRow, state.Tr("audio.eqEnable", "Enable Equalizer"))
	h.eqEnableRow = eqEnableRow
	h.eqEnableNotify.watchBool(&eqEnableRow.Object, eqEnableRow.GetActive, func(v bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.AudioEQEnabled = v })
		h.mw.Cinema.ApplyAudioDSP()
	})
	dspGrp.Add(&eqEnableRow.Widget)

	eqPresetRow := adw.NewComboRow()
	eqPresetRow.SetTitle(state.Tr("audio.eqPreset", "EQ Preset"))
	eqPresetRow.SetModel(gtk.NewStringList([]string{
		state.Tr("audio.eqPreset.flat", "Flat"),
		state.Tr("audio.eqPreset.dialogue", "Dialogue"),
		state.Tr("audio.eqPreset.cinema", "Cinema"),
		state.Tr("audio.eqPreset.music", "Music"),
		state.Tr("audio.eqPreset.bassBoost", "Bass Boost"),
		state.Tr("audio.eqPreset.trebleLift", "Treble Lift"),
		state.Tr("audio.eqPreset.lateNight", "Late Night"),
		state.Tr("audio.eqPreset.custom", "Custom"),
	}))
	setA11yLabel(eqPresetRow, state.Tr("audio.eqPreset", "EQ Preset"))
	h.eqPresetRow = eqPresetRow
	h.eqPresetNotify.watchUint(&eqPresetRow.Object, eqPresetRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(eqPresetIDs) {
			return
		}
		preset := eqPresetIDs[sel]
		if preset == "custom" {
			_ = h.app.Prefs.Update(func(p *models.Preferences) {
				p.AudioEQPreset = "custom"
				p.AudioEQEnabled = true
			})
			h.mw.Cinema.ApplyAudioDSP()
			return
		}
		bands := mpv.EQPresetBands(preset)
		_ = h.app.Prefs.Update(func(p *models.Preferences) {
			p.AudioEQEnabled = preset != "flat"
			p.AudioEQPreset = preset
			p.AudioEQBands = bands
		})
		h.syncPrefEQSliders(bands)
		h.mw.Cinema.ApplyAudioDSP()
	})
	dspGrp.Add(&eqPresetRow.Widget)

	eqGrid := gtk.NewGrid()
	eqGrid.SetColumnHomogeneous(true)
	eqGrid.SetColumnSpacing(2)
	eqGrid.SetMarginTop(SpaceXS)
	eqGrid.SetMarginBottom(SpaceXS)
	eqGrid.SetMarginStart(SpaceXS)
	eqGrid.SetMarginEnd(SpaceXS)
	eqGrid.SetHexpand(true)
	h.buildPrefEQBand(0, eqGrid)
	h.buildPrefEQBand(1, eqGrid)
	h.buildPrefEQBand(2, eqGrid)
	h.buildPrefEQBand(3, eqGrid)
	h.buildPrefEQBand(4, eqGrid)
	h.buildPrefEQBand(5, eqGrid)
	h.buildPrefEQBand(6, eqGrid)
	h.buildPrefEQBand(7, eqGrid)
	h.buildPrefEQBand(8, eqGrid)
	h.buildPrefEQBand(9, eqGrid)
	dspGrp.Add(&eqGrid.Widget)
	page.Add(dspGrp)

	subGrp := adw.NewPreferencesGroup()
	subGrp.SetTitle(state.Tr("subtitle.settingsSection", "Subtitle Studio"))

	subFontRow := adw.NewComboRow()
	subFontRow.SetTitle(state.Tr("subtitle.fontFamily", "Font Family"))
	subFontRow.SetModel(gtk.NewStringList(subFontFamilies))
	setA11yLabel(subFontRow, state.Tr("subtitle.fontFamily", "Font Family"))
	h.subFontRow = subFontRow
	h.subFontNotify.watchUint(&subFontRow.Object, subFontRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(subFontFamilies) {
			return
		}
		f := subFontFamilies[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SubtitleFontFamily = f })
		h.mw.Cinema.ApplySubtitleStyle()
	})
	subGrp.Add(&subFontRow.Widget)

	subWeightRow := adw.NewComboRow()
	subWeightRow.SetTitle(state.Tr("subtitle.fontWeight", "Font Weight"))
	subWeightRow.SetModel(gtk.NewStringList([]string{
		state.Tr("subtitle.weightRegular", "Regular"),
		state.Tr("subtitle.weightMedium", "Medium"),
		state.Tr("subtitle.weightBold", "Bold"),
	}))
	setA11yLabel(subWeightRow, state.Tr("subtitle.fontWeight", "Font Weight"))
	h.subWeightRow = subWeightRow
	h.subWeightNotify.watchUint(&subWeightRow.Object, subWeightRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(subWeights) {
			return
		}
		w := subWeights[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SubtitleWeight = w })
		h.mw.Cinema.ApplySubtitleStyle()
	})
	subGrp.Add(&subWeightRow.Widget)

	subColorRow := adw.NewComboRow()
	subColorRow.SetTitle(state.Tr("subtitle.colorLabel", "Text Color"))
	subColorRow.SetModel(gtk.NewStringList([]string{
		state.Tr("subtitle.colorWhite", "White"),
		state.Tr("subtitle.colorYellow", "Yellow"),
		state.Tr("subtitle.colorCyan", "Cyan"),
		state.Tr("subtitle.colorAmber", "Amber"),
	}))
	setA11yLabel(subColorRow, state.Tr("subtitle.colorLabel", "Text Color"))
	h.subColorRow = subColorRow
	h.subColorNotify.watchUint(&subColorRow.Object, subColorRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(subColors) {
			return
		}
		col := subColors[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SubtitleColor = col })
		h.mw.Cinema.ApplySubtitleStyle()
	})
	subGrp.Add(&subColorRow.Widget)

	subBackdropRow := adw.NewComboRow()
	subBackdropRow.SetTitle(state.Tr("subtitle.backdrop", "Backdrop Style"))
	subBackdropRow.SetModel(gtk.NewStringList([]string{
		state.Tr("subtitle.bgDarkPill", "Dark Pill"),
		state.Tr("subtitle.bgSoftBox", "Soft Box"),
		state.Tr("subtitle.bgOutline", "Outline"),
		state.Tr("subtitle.bgNone", "None"),
	}))
	setA11yLabel(subBackdropRow, state.Tr("subtitle.backdrop", "Backdrop Style"))
	h.subBackdropRow = subBackdropRow
	h.subBackdropNotify.watchUint(&subBackdropRow.Object, subBackdropRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(subBackdrops) {
			return
		}
		bg := subBackdrops[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SubtitleBackdrop = bg })
		h.mw.Cinema.ApplySubtitleStyle()
	})
	subGrp.Add(&subBackdropRow.Widget)

	subScales := []float64{0.85, 1.0, 1.2, 1.4}
	subScaleRow := adw.NewComboRow()
	subScaleRow.SetTitle(state.Tr("subtitle.sizeLabel", "Subtitle Scale"))
	subScaleRow.SetModel(gtk.NewStringList([]string{"85%", "100%", "120%", "140%"}))
	setA11yLabel(subScaleRow, state.Tr("subtitle.sizeLabel", "Subtitle Scale"))
	h.subScaleRow = subScaleRow
	h.subScaleNotify.watchUint(&subScaleRow.Object, subScaleRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(subScales) {
			return
		}
		sc := subScales[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SubtitleFontScale = sc })
		h.mw.Cinema.ApplySubtitleStyle()
	})
	subGrp.Add(&subScaleRow.Widget)

	posRow := adw.NewActionRow()
	posRow.SetTitle(state.Tr("subtitle.verticalPosition", "Vertical Position"))
	posBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	posBox.SetValign(gtk.AlignCenterValue)
	posScale := gtk.NewScaleWithRange(gtk.OrientationHorizontalValue, 0, 40, 2)
	posScale.SetDrawValue(false)
	posScale.SetSizeRequest(160, -1)
	posLbl := gtk.NewLabel("0%")
	posLbl.AddCssClass("numeric")
	posLbl.AddCssClass("caption")
	posLbl.SetWidthChars(4)
	h.subPosScale = posScale
	h.subPosLbl = posLbl
	h.onSubPos = func(r gtk.Range) {
		val := r.GetValue()
		h.subPosLbl.SetText(fmt.Sprintf("%.0f%%", val))
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SubtitlePosPercent = val })
		h.mw.Cinema.ApplySubtitleStyle()
	}
	posScale.ConnectValueChanged(&h.onSubPos)
	posBox.Append(&posScale.Widget)
	posBox.Append(&posLbl.Widget)
	posRow.AddSuffix(&posBox.Widget)
	subGrp.Add(&posRow.Widget)

	margRow := adw.NewActionRow()
	margRow.SetTitle(state.Tr("subtitle.verticalMargin", "Vertical Margin"))
	margBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	margBox.SetValign(gtk.AlignCenterValue)
	margScale := gtk.NewScaleWithRange(gtk.OrientationHorizontalValue, 4, 96, 2)
	margScale.SetDrawValue(false)
	margScale.SetSizeRequest(160, -1)
	margScale.SetValue(18)
	margLbl := gtk.NewLabel("18px")
	margLbl.AddCssClass("numeric")
	margLbl.AddCssClass("caption")
	margLbl.SetWidthChars(5)
	h.subMarginScale = margScale
	h.subMarginLbl = margLbl
	h.onSubMargin = func(r gtk.Range) {
		val := int(r.GetValue())
		h.subMarginLbl.SetText(fmt.Sprintf("%dpx", val))
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SubtitleMarginPx = val })
		h.mw.Cinema.ApplySubtitleStyle()
	}
	margScale.ConnectValueChanged(&h.onSubMargin)
	margBox.Append(&margScale.Widget)
	margBox.Append(&margLbl.Widget)
	margRow.AddSuffix(&margBox.Widget)
	subGrp.Add(&margRow.Widget)

	sub2TopRow := adw.NewSwitchRow()
	sub2TopRow.SetTitle(state.Tr("subtitle.secondaryTopAnchored", "Anchor secondary subtitles at top"))
	setA11yLabel(sub2TopRow, state.Tr("subtitle.secondaryTopAnchored", "Anchor secondary subtitles at top"))
	h.sub2TopRow = sub2TopRow
	h.sub2TopNotify.watchBool(&sub2TopRow.Object, sub2TopRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.SecondarySubtitleTopAnchored = on })
		h.mw.Cinema.ApplySubtitleStyle()
	})
	subGrp.Add(&sub2TopRow.Widget)

	shotSubsRow := adw.NewSwitchRow()
	shotSubsRow.SetTitle(state.Tr("screenshot.includeSubtitles", "Include subtitles in screenshots"))
	setA11yLabel(shotSubsRow, state.Tr("screenshot.includeSubtitles", "Include subtitles in screenshots"))
	h.screenshotSubsRow = shotSubsRow
	h.screenshotSubNotify.watchBool(&shotSubsRow.Object, shotSubsRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.ScreenshotIncludeSubtitles = on })
	})
	subGrp.Add(&shotSubsRow.Widget)

	page.Add(subGrp)

	dlg.Add(page)
}

func (h *PreferencesDialogHolder) buildPrefEQBand(idx int, grid *gtk.Grid) {
	col := gtk.NewBox(gtk.OrientationVerticalValue, 2)
	col.SetHexpand(true)
	col.SetHalign(gtk.AlignCenterValue)
	dbLbl := gtk.NewLabel("0")
	dbLbl.AddCssClass("scena-eq-label")
	dbLbl.AddCssClass("numeric")
	scl := gtk.NewScaleWithRange(gtk.OrientationVerticalValue, -12, 12, 0.5)
	scl.SetInverted(true)
	scl.SetDrawValue(false)
	scl.SetValue(0)
	scl.AddCssClass("scena-eq-slider")
	setA11yLabel(scl, trFmt("a11y.eqBandFormat", "EQ %@ Hz", mpv.EQBandLabels[idx]))
	hzLbl := gtk.NewLabel(mpv.EQBandLabels[idx])
	hzLbl.AddCssClass("scena-eq-label")
	hzLbl.AddCssClass("numeric")

	bandIdx := idx
	h.eqBands[bandIdx].scale = scl
	h.eqBands[bandIdx].dbLbl = dbLbl
	h.eqBands[bandIdx].onChanged = func(r gtk.Range) {
		val := r.GetValue()
		h.eqBands[bandIdx].dbLbl.SetText(fmt.Sprintf("%+.0f", val))
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) {
			p.AudioEQEnabled = true
			p.AudioEQPreset = "custom"
			p.AudioEQBands[bandIdx] = val
		})
		if h.eqPresetRow != nil {
			if ci := slices.Index(eqPresetIDs, "custom"); ci >= 0 {
				h.suppressEvents = true
				h.eqPresetRow.SetSelected(uint32(ci))
				h.suppressEvents = false
			}
		}
		h.mw.Cinema.ApplyAudioDSP()
	}
	scl.ConnectValueChanged(&h.eqBands[bandIdx].onChanged)
	col.Append(&dbLbl.Widget)
	col.Append(&scl.Widget)
	col.Append(&hzLbl.Widget)
	grid.Attach(&col.Widget, int32(idx), 0, 1, 1)
}

func (h *PreferencesDialogHolder) syncPrefEQSliders(bands [10]float64) {
	prev := h.suppressEvents
	h.suppressEvents = true
	for i := 0; i < 10; i++ {
		if h.eqBands[i].scale != nil {
			h.eqBands[i].scale.SetValue(bands[i])
			h.eqBands[i].dbLbl.SetText(fmt.Sprintf("%+.0f", bands[i]))
		}
	}
	h.suppressEvents = prev
}

func (h *PreferencesDialogHolder) adjustPrefAudioDelay(deltaMS int) {
	next := 0
	_ = h.app.Prefs.Update(func(p *models.Preferences) {
		p.AudioDelayMS += deltaMS
		if p.AudioDelayMS < -5000 {
			p.AudioDelayMS = -5000
		}
		if p.AudioDelayMS > 5000 {
			p.AudioDelayMS = 5000
		}
		next = p.AudioDelayMS
	})
	if h.mw.Cinema != nil && h.mw.Cinema.player != nil {
		h.mw.Cinema.player.SetAudioDelay(float64(next) / 1000.0)
	}
	if h.audioDelayLbl != nil {
		h.audioDelayLbl.SetText(formatAudioDelayLabel(next))
	}
}

func (h *PreferencesDialogHolder) buildChannelsPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.channels", "Channels"))
	page.SetIconName("applications-multimedia-symbolic")
	h.pagesByName["channels"] = page

	// Master Web Channels toggle backed by shared channels-state.json.
	masterGrp := adw.NewPreferencesGroup()
	masterGrp.SetTitle(state.Tr("settings.channels", "Web Channels"))
	masterGrp.SetDescription(state.Tr("settings.webChannelsMasterDescription", "Turning Web Channels off hides them from the sidebar and releases active web sessions while preserving logins, order, and preferences."))

	masterRow := adw.NewSwitchRow()
	masterRow.SetTitle(state.Tr("settings.webChannelsMasterToggle", "Enable Web Channels"))
	setA11yLabel(masterRow, state.Tr("settings.webChannelsMasterToggle", "Enable Web Channels"))
	h.masterChanRow = masterRow
	h.masterChanNotify.watchBool(&masterRow.Object, masterRow.GetActive, func(active bool) {
		if h.suppressEvents {
			return
		}
		if h.app.ChannelsState != nil {
			if err := h.app.ChannelsState.SetMasterEnabled(active); err != nil {
				h.mw.ShowToast(state.Tr("settings.updateChannelsFailedPrefix", "Failed to update channels state: ") + err.Error())
				return
			}
		}
		if !active {
			h.mw.WebChannel.ShutdownClient()
		}
		h.mw.RebuildSidebar()
		h.Refresh()
	})
	masterGrp.Add(&masterRow.Widget)

	masterBanner := adw.NewActionRow()
	masterBanner.SetTitle(state.Tr("settings.webChannelsDisabledBanner", "Web Channels are turned off."))
	masterBanner.SetVisible(false)
	h.masterBanner = masterBanner
	masterGrp.Add(&masterBanner.Widget)

	// Add / Import custom channel + Secret reveal shortcut button.
	actionsRow := adw.NewActionRow()
	actionsRow.SetTitle(state.Tr("plugins.sectionChannels", "Custom Channels"))
	btnBox := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	btnBox.SetValign(gtk.AlignCenterValue)

	addBtn := gtk.NewButtonWithLabel(state.Tr("plugins.addChannel", "Add Channel…"))
	addBtn.AddCssClass("suggested-action")
	setA11yLabel(addBtn, state.Tr("plugins.addChannel", "Add Channel"))
	h.onAddChannel = func(_ gtk.Button) { h.promptAddCustomChannel() }
	addBtn.ConnectClicked(&h.onAddChannel)

	impBtn := gtk.NewButtonWithLabel(state.Tr("plugins.import", "Import…"))
	setA11yLabel(impBtn, state.Tr("plugins.import", "Import channel JSON"))
	h.onImportChannel = func(_ gtk.Button) { h.promptImportChannelJSON() }
	impBtn.ConnectClicked(&h.onImportChannel)

	secBtn := gtk.NewButtonWithLabel(state.Tr("nav.sectionSecret", "Secret"))
	secBtn.SetTooltipText(state.Tr("nav.revealSecretPlugins", "Reveal Secret Plugins") + " (Ctrl+Alt+Shift+H)")
	setA11yLabel(secBtn, state.Tr("nav.revealSecretPlugins", "Toggle Secret Channels"))
	h.onToggleSecret = func(_ gtk.Button) { h.app.ToggleSecretRevealed() }
	secBtn.ConnectClicked(&h.onToggleSecret)

	btnBox.Append(&addBtn.Widget)
	btnBox.Append(&impBtn.Widget)
	btnBox.Append(&secBtn.Widget)
	actionsRow.AddSuffix(&btnBox.Widget)
	masterGrp.Add(&actionsRow.Widget)
	page.Add(masterGrp)

	// Shared profile & website appearance.
	profileGrp := adw.NewPreferencesGroup()
	profileGrp.SetTitle(state.Tr("settings.unifiedSharedProfile", "Unified Shared Profile"))

	preferDarkRow := adw.NewSwitchRow()
	preferDarkRow.SetTitle(state.Tr("settings.preferDarkThemeOnWebChannels", "Prefer Dark Theme on Websites"))
	setA11yLabel(preferDarkRow, state.Tr("settings.preferDarkThemeOnWebChannels", "Prefer Dark Theme on Websites"))
	h.preferDarkWebRow = preferDarkRow
	h.preferDarkWebNotify.watchBool(&preferDarkRow.Object, preferDarkRow.GetActive, func(active bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.SetPreferDarkThemeOnWebsites(active); err != nil {
			h.mw.ShowToast(err.Error())
			return
		}
		h.mw.WebChannel.SyncColorScheme(active && h.app.IsDarkMode())
	})
	profileGrp.Add(&preferDarkRow.Widget)

	clearSecRow := adw.NewSwitchRow()
	clearSecRow.SetTitle(state.Tr("settings.clearSecretOnExit", "Clear Secret Profile on Exit"))
	clearSecRow.SetSubtitle(state.Tr("settings.clearSecretOnExitDesc", "Wipe the isolated Secret profile cache directory when Scena closes"))
	setA11yLabel(clearSecRow, state.Tr("settings.clearSecretOnExit", "Clear Secret Profile on Exit"))
	h.clearSecExitRow = clearSecRow
	h.clearSecExitNotify.watchBool(&clearSecRow.Object, clearSecRow.GetActive, func(v bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.ClearSecretOnExit = v })
	})
	profileGrp.Add(&clearSecRow.Widget)

	resetSharedRow := adw.NewActionRow()
	resetSharedRow.SetTitle(state.Tr("settings.resetSharedProfile", "Reset Shared Default Profile"))
	resetBtn := gtk.NewButtonWithLabel(state.Tr("action.retry", "Reset…"))
	resetBtn.AddCssClass("destructive-action")
	resetBtn.SetValign(gtk.AlignCenterValue)
	setA11yLabel(resetBtn, state.Tr("settings.resetSharedProfile", "Reset Shared Default Profile"))
	h.onResetShared = func(_ gtk.Button) {
		h.mw.ConfirmDestructive(
			state.Tr("settings.resetSharedProfile", "Reset Shared Default Profile?"),
			state.Tr("settings.sharedProfileResetBody", "This deletes cookies and cached logins for all channels using the shared Default profile."),
			state.Tr("settings.resetSharedProfile", "Reset Profile"),
			func() {
				h.mw.WebChannel.ShutdownClient()
				defDir := filepath.Join(h.app.Prefs.WebChannelsRoot(), h.app.Catalog.DefaultProfileUUID)
				if err := os.RemoveAll(defDir); err != nil {
					h.mw.ShowToast(err.Error())
					return
				}
				h.mw.ShowToast(state.Tr("settings.resetSharedProfile", "Shared Default profile reset"))
			},
		)
	}
	resetBtn.ConnectClicked(&h.onResetShared)
	resetSharedRow.AddSuffix(&resetBtn.Widget)
	profileGrp.Add(&resetSharedRow.Widget)
	page.Add(profileGrp)

	// Search & category filter + clean single-line channel list (rebuilt live on reorder/add/import/remove).
	filterGrp := adw.NewPreferencesGroup()
	filterGrp.SetTitle(fmt.Sprintf(state.Tr("settings.channelsValidatedFormat", "Streaming Channels (%d validated)"), len(h.app.Catalog.Channels)))
	h.chanFilterGrp = filterGrp
	filterBar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	filterBar.SetMarginBottom(SpaceSM)
	search := gtk.NewSearchEntry()
	search.SetPlaceholderText(state.Tr("plugins.searchPlaceholder", "Filter by name, host, or ID…"))
	search.SetHexpand(true)
	setA11yLabel(search, state.Tr("plugins.searchPlaceholder", "Filter channels"))
	h.chanSearch = search
	h.onChanSearch = func(e gtk.SearchEntry) {
		h.chanFilterQuery = strings.ToLower(strings.TrimSpace(e.GetText()))
		h.applyChannelFilter()
	}
	search.ConnectSearchChanged(&h.onChanSearch)

	cats := []string{"all", "international", "cn", "music", "reading", "custom"}
	catDrop := gtk.NewDropDown(gtk.NewStringList([]string{
		state.Tr("channels.categoryAll", "All"),
		state.Tr("channels.categoryInternational", "International"),
		state.Tr("channels.categoryCN", "CN"),
		state.Tr("channels.categoryMusic", "Listening"),
		state.Tr("channels.categoryReading", "Reading"),
		state.Tr("channels.categoryCustom", "Custom"),
	}), nil)
	setA11yLabel(catDrop, state.Tr("plugins.category", "Category filter"))
	h.chanCatDrop = catDrop
	h.chanCatNotify.watchUint(&catDrop.Object, catDrop.GetSelected, func(sel uint32) {
		if int(sel) >= 0 && int(sel) < len(cats) {
			h.chanFilterCat = cats[sel]
			h.applyChannelFilter()
		}
	})
	filterBar.Append(&search.Widget)
	filterBar.Append(&catDrop.Widget)
	filterGrp.Add(&filterBar.Widget)

	chanList := gtk.NewListBox()
	chanList.AddCssClass("boxed-list")
	chanList.SetSelectionMode(gtk.SelectionNoneValue)
	h.chanListBox = chanList
	h.rebuildChannelRows()
	filterGrp.Add(&chanList.Widget)
	page.Add(filterGrp)
	dlg.Add(page)
}

func (h *PreferencesDialogHolder) buildPluginsPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.plugins", "Plugins"))
	page.SetIconName("application-x-addon-symbolic")
	h.pagesByName["plugins"] = page

	wvGrp := adw.NewPreferencesGroup()
	wvGrp.SetTitle(state.Tr("settings.widevineTitle", "Widevine CDM (Runtime Discovery)"))
	wvGrp.SetDescription(state.Tr("settings.drmNoBundledNote", "Zero bundled DRM binaries — runtime discovery only or Open in Browser fallback."))
	wvRow := adw.NewActionRow()
	chooseWV := gtk.NewButtonWithLabel(state.Tr("settings.widevineChoosePath", "Choose Path…"))
	chooseWV.SetValign(gtk.AlignCenterValue)
	setA11yLabel(chooseWV, state.Tr("settings.widevineChoosePath", "Choose Widevine CDM path"))
	h.onChooseWV = func(_ gtk.Button) {
		fd := gtk.NewFileDialog()
		fd.SetTitle(state.Tr("settings.widevineSelectFolder", "Select WidevineCdm Directory"))
		cb, token := registerAsyncCallback(func(resPtr uintptr) {
			f, err := fd.SelectFolderFinish(wrapAsyncResult(resPtr))
			if err != nil || f == nil {
				return
			}
			chosen := f.GetPath()
			if chosen == "" {
				return
			}
			if err := h.app.Prefs.Update(func(p *models.Preferences) { p.WidevineCDMPath = chosen }); err != nil {
				h.mw.ShowToast(state.Tr("settings.saveWidevineFailedPrefix", "Failed to save Widevine CDM path: ") + err.Error())
				return
			}
			h.Refresh()
			h.mw.WebChannel.RefreshWidevineBanner()
		})
		fd.SelectFolder(&h.mw.Win.Window, nil, cb, token)
	}
	chooseWV.ConnectClicked(&h.onChooseWV)
	wvRow.AddSuffix(&chooseWV.Widget)
	wvGrp.Add(&wvRow.Widget)
	h.wvRow = wvRow
	page.Add(wvGrp)

	extraGrp := adw.NewPreferencesGroup()
	extraGrp.SetTitle(state.Tr("plugins.addChannelAllowedHosts", "Extra Allowed Hosts"))
	extraBox := gtk.NewListBox()
	extraBox.AddCssClass("boxed-list")
	extraBox.SetSelectionMode(gtk.SelectionNoneValue)
	extraBox.SetActivateOnSingleClick(true)
	h.onExtraHostRevoke = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(h.extraHostItems) {
			return
		}
		pair := h.extraHostItems[idx]
		if h.app.ChannelsState != nil {
			_ = h.app.ChannelsState.RemoveExtraAllowedHost(pair[0], pair[1])
		}
		_ = h.app.Prefs.RemoveExtraAllowedHost(pair[0], pair[1])
		h.mw.WebChannel.RebindActiveIfMatches(pair[0])
		h.Refresh()
		h.mw.ShowToast(trFmt("settings.revokedHostFormat", "Revoked host: %@", pair[1]))
	}
	extraBox.ConnectRowActivated(&h.onExtraHostRevoke)
	extraGrp.Add(&extraBox.Widget)
	h.extraHostsBox = extraBox
	page.Add(extraGrp)

	// Runtime diagnostics & yt-dlp plugin status.
	diagGrp := adw.NewPreferencesGroup()
	diagGrp.SetTitle(escMarkup(state.Tr("plugins.sectionCore", "Core & External Plugins")))
	coreRow := adw.NewActionRow()
	coreRow.SetTitle(state.Tr("settings.rustCoreKernelCabi", "Rust Core Kernel (cabi-bytes)"))
	if h.app.Kernel != nil {
		coreRow.SetSubtitle(trFmt("settings.coreConnectedFormat", "Connected · ABI v%d · %@", h.app.Kernel.ABIVersion(), h.app.Kernel.ResolvedPath()))
	} else {
		coreRow.SetSubtitle(state.Tr("settings.coreUnavailable", "Unavailable (fail-closed)") + " · " + h.app.KernelError())
	}
	diagGrp.Add(&coreRow.Widget)

	ytRow := adw.NewActionRow()
	ytRow.SetTitle(state.Tr("settings.ytDlpPluginTitle", "yt-dlp JSON-RPC Plugin"))
	if bin := extplugin.LocateYtDlpExecutable(); bin != "" {
		ytRow.SetSubtitle(bin)
	} else {
		ytRow.SetSubtitle(state.Tr("settings.ytDlpNotInstalled", "Not installed (plugins/yt-dlp/bin/scena-ytdlp)"))
	}
	diagGrp.Add(&ytRow.Widget)

	cefRow := adw.NewActionRow()
	cefRow.SetTitle(state.Tr("settings.cefHelperSubprocess", "CEF Helper Subprocess"))
	if bin := cefclient.ResolveHelperBinary(); bin != "" {
		cefRow.SetSubtitle(bin)
	} else {
		cefRow.SetSubtitle(state.Tr("settings.cefNotBuilt", "Not built yet (run scripts/build-linux.sh with CEF_ROOT)"))
	}
	diagGrp.Add(&cefRow.Widget)

	cfgRow := adw.NewActionRow()
	cfgRow.SetTitle(state.Tr("settings.configDir", "Config Directory"))
	cfgRow.SetSubtitle(h.app.Prefs.ConfigDir())
	diagGrp.Add(&cfgRow.Widget)
	page.Add(diagGrp)

	dlg.Add(page)
}


