package ui

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/cefclient"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/extplugin"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type channelPrefRow struct {
	pluginID       string
	name           string
	category       string
	hostsLower     string
	isCustom       bool
	row            *adw.ExpanderRow
	enabledSwitch  *adw.SwitchRow
	isolatedSwitch *adw.SwitchRow
	secretSwitch   *adw.SwitchRow
	pinSwitch      *adw.SwitchRow
	enabledNotify  notifySlot
	isoNotify      notifySlot
	secretNotify   notifySlot
	pinNotify      notifySlot
	onMoveUp       func(gtk.Button)
	onMoveDown     func(gtk.Button)
	onRemove       func(gtk.Button)
}

// PreferencesDialogHolder owns a SINGLE lazily-built AdwPreferencesDialog (6 pages:
// General, Playback, Channels, Plugins, Video Wall, Ratings) and all retained signal callbacks.
type PreferencesDialogHolder struct {
	Dialog         *adw.PreferencesDialog
	app            *AppController
	mw             *MainWindow
	suppressEvents bool
	pagesByName    map[string]*adw.PreferencesPage

	themeRow        *adw.ComboRow
	addFolderRow    *adw.ActionRow
	folderRowsBox   *gtk.ListBox
	folderPaths     []string
	wvSummaryRow    *adw.ActionRow
	wvRow           *adw.ActionRow
	autoNextRow     *adw.SwitchRow
	loopRow         *adw.SwitchRow
	speedRow        *adw.ComboRow
	eqEnableRow     *adw.SwitchRow
	eqPresetRow     *adw.ComboRow
	subScaleRow     *adw.ComboRow
	masterChanRow   *adw.SwitchRow
	masterBanner    *adw.ActionRow
	chanSearch      *gtk.SearchEntry
	chanCatDrop     *gtk.DropDown
	chanFilterCat   string
	chanFilterQuery string
	clearSecExitRow *adw.SwitchRow
	extraHostsBox   *gtk.ListBox
	extraHostItems  [][2]string
	channelRows     []*channelPrefRow
	wallLayoutRow   *adw.ComboRow
	heatDirectorRow *adw.SwitchRow
	doubanRow       *adw.SwitchRow
	imdbStatusRow   *adw.ActionRow
	cacheStatusRow  *adw.ActionRow

	addChanDlg     *adw.AlertDialog
	addChanNameEnt *gtk.Entry
	addChanURLEnt  *gtk.Entry
	addChanSecChk  *gtk.CheckButton

	themeNotify        notifySlot
	autoNextNotify     notifySlot
	loopNotify         notifySlot
	speedNotify        notifySlot
	eqEnableNotify     notifySlot
	eqPresetNotify     notifySlot
	subScaleNotify     notifySlot
	masterChanNotify   notifySlot
	chanCatNotify      notifySlot
	clearSecExitNotify notifySlot
	wallLayoutNotify   notifySlot
	heatDirectorNotify notifySlot
	doubanNotify       notifySlot
	onAddFolder        func(gtk.Button)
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
	dlg.SetSearchEnabled(true)
	h.Dialog = dlg

	h.buildGeneralPage(dlg)
	h.buildPlaybackPage(dlg)
	h.buildChannelsPage(dlg)
	h.buildPluginsPage(dlg)
	h.buildVideoWallPage(dlg)
	h.buildRatingsPage(dlg)

	h.Refresh()
	return h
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
			h.mw.ShowToast("Failed to save theme: " + err.Error())
			return
		}
		h.app.ApplyTheme(mode)
	})
	appearGrp.Add(&themeRow.Widget)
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
				h.mw.ShowToast("Failed to save library folder: " + err.Error())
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
					h.mw.ShowToast("Failed to remove folder: " + err.Error())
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

	wvSummaryGrp := adw.NewPreferencesGroup()
	wvSummaryGrp.SetTitle(state.Tr("settings.drmRuntimeStatus", "DRM Runtime Status"))
	wvSummaryRow := adw.NewActionRow()
	h.wvSummaryRow = wvSummaryRow
	wvSummaryGrp.Add(&wvSummaryRow.Widget)
	page.Add(wvSummaryGrp)

	dlg.Add(page)
}

func (h *PreferencesDialogHolder) buildPlaybackPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.playback", "Playback"))
	page.SetIconName("media-playback-start-symbolic")
	h.pagesByName["playback"] = page

	playGrp := adw.NewPreferencesGroup()
	playGrp.SetTitle(state.Tr("cinema.title", "Cinema Player (libmpv)"))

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
			h.mw.ShowToast("Failed to save auto-next: " + err.Error())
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
			h.mw.ShowToast("Failed to save loop setting: " + err.Error())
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
				h.mw.ShowToast("Failed to save playback speed: " + err.Error())
				return
			}
			h.mw.Cinema.SetSpeed(sp)
		}
	})
	playGrp.Add(&speedRow.Widget)
	page.Add(playGrp)

	dspGrp := adw.NewPreferencesGroup()
	dspGrp.SetTitle(escMarkup(state.Tr("audio.dspSection", "Audio DSP & 10-Band EQ")))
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

	eqPresets := []string{"flat", "dialogue", "cinema", "music", "bassBoost", "trebleLift", "lateNight"}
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
	}))
	setA11yLabel(eqPresetRow, state.Tr("audio.eqPreset", "EQ Preset"))
	h.eqPresetRow = eqPresetRow
	h.eqPresetNotify.watchUint(&eqPresetRow.Object, eqPresetRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(eqPresets) {
			return
		}
		preset := eqPresets[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.AudioEQPreset = preset })
		h.mw.Cinema.ApplyAudioDSP()
	})
	dspGrp.Add(&eqPresetRow.Widget)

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
	dspGrp.Add(&subScaleRow.Widget)
	page.Add(dspGrp)

	dlg.Add(page)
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
				h.mw.ShowToast("Failed to update channels state: " + err.Error())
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
	actionsRow.SetTitle(state.Tr("plugins.sectionChannels", "Manage Custom Channels"))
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

	secBtn := gtk.NewButtonWithLabel(state.Tr("nav.revealSecretPlugins", "Secret (Ctrl+Alt+Shift+H)"))
	setA11yLabel(secBtn, state.Tr("nav.revealSecretPlugins", "Toggle Secret Channels"))
	h.onToggleSecret = func(_ gtk.Button) { h.app.ToggleSecretRevealed() }
	secBtn.ConnectClicked(&h.onToggleSecret)

	btnBox.Append(&addBtn.Widget)
	btnBox.Append(&impBtn.Widget)
	btnBox.Append(&secBtn.Widget)
	actionsRow.AddSuffix(&btnBox.Widget)
	masterGrp.Add(&actionsRow.Widget)
	page.Add(masterGrp)

	// Shared profile & Widevine.
	profileGrp := adw.NewPreferencesGroup()
	profileGrp.SetTitle(state.Tr("settings.unifiedSharedProfile", "Unified Shared Profile"))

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
			"Reset Shared Default Profile?",
			"This deletes cookies and cached logins for all channels using the shared Default profile.",
			"Reset Profile",
			func() {
				h.mw.WebChannel.ShutdownClient()
				defDir := filepath.Join(h.app.Prefs.WebChannelsRoot(), h.app.Catalog.DefaultProfileUUID)
				if err := os.RemoveAll(defDir); err != nil {
					h.mw.ShowToast("Failed to reset profile: " + err.Error())
					return
				}
				h.mw.ShowToast("Shared Default profile reset")
			},
		)
	}
	resetBtn.ConnectClicked(&h.onResetShared)
	resetSharedRow.AddSuffix(&resetBtn.Widget)
	profileGrp.Add(&resetSharedRow.Widget)
	page.Add(profileGrp)

	// Search & category filter.
	filterGrp := adw.NewPreferencesGroup()
	filterGrp.SetTitle(fmt.Sprintf(state.Tr("settings.channelsValidatedFormat", "Streaming Channels (%d validated)"), len(h.app.Catalog.Channels)))
	filterBar := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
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

	ordered := h.app.Catalog.Channels
	if h.app.ChannelsState != nil {
		ordered = h.app.Catalog.OrderedChannels(h.app.ChannelsState.Snapshot().ChannelOrder)
	}
	for _, ch := range ordered {
		cr := buildChannelPrefRow(h, ch)
		h.channelRows = append(h.channelRows, cr)
		filterGrp.Add(&cr.row.Widget)
	}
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
				h.mw.ShowToast("Failed to save Widevine CDM path: " + err.Error())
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
		h.mw.ShowToast("Revoked host: " + pair[1])
	}
	extraBox.ConnectRowActivated(&h.onExtraHostRevoke)
	extraGrp.Add(&extraBox.Widget)
	h.extraHostsBox = extraBox
	page.Add(extraGrp)

	// Runtime diagnostics & yt-dlp plugin status.
	diagGrp := adw.NewPreferencesGroup()
	diagGrp.SetTitle(escMarkup(state.Tr("plugins.sectionCore", "Core & External Plugins")))
	coreRow := adw.NewActionRow()
	coreRow.SetTitle("Rust Core Kernel (cabi-bytes)")
	if h.app.Kernel != nil {
		coreRow.SetSubtitle(fmt.Sprintf("Connected · ABI v%d · %s", h.app.Kernel.ABIVersion(), h.app.Kernel.ResolvedPath()))
	} else {
		coreRow.SetSubtitle(state.Tr("settings.coreUnavailable", "Unavailable (fail-closed)") + " · " + h.app.KernelError())
	}
	diagGrp.Add(&coreRow.Widget)

	ytRow := adw.NewActionRow()
	ytRow.SetTitle("yt-dlp JSON-RPC Plugin")
	if bin := extplugin.LocateYtDlpExecutable(); bin != "" {
		ytRow.SetSubtitle(bin)
	} else {
		ytRow.SetSubtitle("Not installed (plugins/yt-dlp/bin/scena-ytdlp)")
	}
	diagGrp.Add(&ytRow.Widget)

	cefRow := adw.NewActionRow()
	cefRow.SetTitle(state.Tr("settings.cefHelperSubprocess", "CEF Helper Subprocess"))
	if bin := cefclient.ResolveHelperBinary(); bin != "" {
		cefRow.SetSubtitle(bin)
	} else {
		cefRow.SetSubtitle("Not built yet (run scripts/build-linux.sh with CEF_ROOT)")
	}
	diagGrp.Add(&cefRow.Widget)

	cfgRow := adw.NewActionRow()
	cfgRow.SetTitle(state.Tr("settings.configDir", "Config Directory"))
	cfgRow.SetSubtitle(h.app.Prefs.ConfigDir())
	diagGrp.Add(&cfgRow.Widget)
	page.Add(diagGrp)

	dlg.Add(page)
}

func (h *PreferencesDialogHolder) buildVideoWallPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.videoWall", "Video Wall"))
	page.SetIconName("view-grid-symbolic")
	h.pagesByName["videowall"] = page

	grp := adw.NewPreferencesGroup()
	grp.SetTitle(state.Tr("settings.tubeWall", "Video Wall"))

	layouts := []string{"1x2", "2x2", "2x3", "stageRail"}
	layoutRow := adw.NewComboRow()
	layoutRow.SetTitle(state.Tr("wall.layout", "Grid Layout"))
	layoutRow.SetModel(gtk.NewStringList([]string{"1×2", "2×2", "2×3", "Stage + Rail"}))
	setA11yLabel(layoutRow, state.Tr("wall.layout", "Video Wall layout"))
	h.wallLayoutRow = layoutRow
	h.wallLayoutNotify.watchUint(&layoutRow.Object, layoutRow.GetSelected, func(sel uint32) {
		if h.suppressEvents || int(sel) >= len(layouts) {
			return
		}
		lay := layouts[sel]
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.WallLayout = lay })
		h.mw.VideoWall.SetLayout(lay)
	})
	grp.Add(&layoutRow.Widget)

	heatRow := adw.NewSwitchRow()
	heatRow.SetTitle(state.Tr("wall.heatDirector", "Heat Director (Most Replayed Auto-Focus)"))
	heatRow.SetSubtitle("Automatically switch active audio toward peak engagement segments from .info.json heatmaps.")
	setA11yLabel(heatRow, state.Tr("wall.heatDirector", "Heat Director"))
	h.heatDirectorRow = heatRow
	h.heatDirectorNotify.watchBool(&heatRow.Object, heatRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.Update(func(p *models.Preferences) { p.HeatDirectorEnabled = on })
		h.mw.VideoWall.SetHeatDirector(on)
	})
	grp.Add(&heatRow.Widget)
	page.Add(grp)
	dlg.Add(page)
}

func (h *PreferencesDialogHolder) buildRatingsPage(dlg *adw.PreferencesDialog) {
	page := adw.NewPreferencesPage()
	page.SetTitle(state.Tr("settings.tab.ratings", "Ratings"))
	page.SetIconName("starred-symbolic")
	h.pagesByName["ratings"] = page

	grp := adw.NewPreferencesGroup()
	grp.SetTitle(escMarkup(state.Tr("ratings.sectionTitle", "Ratings & Availability")))

	// Opt-in Douban lookup (ENABLED — no longer hardcoded disabled!).
	doubanRow := adw.NewSwitchRow()
	doubanRow.SetTitle(state.Tr("settings.doubanRatingsEnabled", "Enable Douban Ratings Lookup"))
	doubanRow.SetSubtitle("Opt-in external ratings enrichment (cached locally via Rust SQLite cache; off by default).")
	setA11yLabel(doubanRow, state.Tr("settings.doubanRatingsEnabled", "Enable Douban Ratings Lookup"))
	h.doubanRow = doubanRow
	h.doubanNotify.watchBool(&doubanRow.Object, doubanRow.GetActive, func(on bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.Update(func(p *models.Preferences) { p.DoubanEnabled = on }); err != nil {
			h.mw.ShowToast("Failed to save Douban setting: " + err.Error())
		}
	})
	grp.Add(&doubanRow.Widget)

	imdbRow := adw.NewActionRow()
	imdbRow.SetTitle("IMDb Offline SQLite Database")
	impBtn := gtk.NewButtonWithLabel("Import title.ratings.tsv.gz…")
	impBtn.AddCssClass("suggested-action")
	impBtn.SetValign(gtk.AlignCenterValue)
	setA11yLabel(impBtn, "Import IMDb gzip dataset")
	h.onImportIMDb = func(_ gtk.Button) { h.promptImportIMDbGzip() }
	impBtn.ConnectClicked(&h.onImportIMDb)
	imdbRow.AddSuffix(&impBtn.Widget)
	h.imdbStatusRow = imdbRow
	grp.Add(&imdbRow.Widget)

	cacheRow := adw.NewActionRow()
	cacheRow.SetTitle(escMarkup("Ratings & Match Pin Cache"))
	cacheBtns := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	cacheBtns.SetValign(gtk.AlignCenterValue)
	expBtn := gtk.NewButtonWithLabel("Clear Expired")
	setA11yLabel(expBtn, "Clear expired ratings cache entries")
	h.onClearExpired = func(_ gtk.Button) {
		if h.app.Kernel == nil || h.app.RatingsCacheHandle == "" {
			h.mw.ShowToast("Ratings cache unavailable")
			return
		}
		res, err := h.app.Kernel.ClearExpiredRatingsCache(h.app.RatingsCacheHandle)
		if err != nil {
			h.mw.ShowToast("Clear expired failed: " + err.Error())
			return
		}
		h.mw.ShowToast(fmt.Sprintf("Cleared expired (idMap=%d, douban=%d, tmdb=%d)", res.Deleted.IDMap, res.Deleted.DoubanCache, res.Deleted.TMDBCache))
		h.Refresh()
	}
	expBtn.ConnectClicked(&h.onClearExpired)

	clrBtn := gtk.NewButtonWithLabel(state.Tr("settings.tmdbPurgeCache", "Purge Cache"))
	clrBtn.AddCssClass("destructive-action")
	setA11yLabel(clrBtn, state.Tr("settings.tmdbPurgeCache", "Purge ratings cache preserving pins"))
	h.onClearCache = func(_ gtk.Button) {
		if h.app.Kernel == nil || h.app.RatingsCacheHandle == "" {
			return
		}
		if err := h.app.Kernel.ClearRatingsCachePreservingPins(h.app.RatingsCacheHandle); err != nil {
			h.mw.ShowToast("Purge cache failed: " + err.Error())
			return
		}
		h.mw.ShowToast(state.Tr("settings.tmdbCachePurged", "Metadata cache cleared (manual pins preserved)."))
		h.Refresh()
	}
	clrBtn.ConnectClicked(&h.onClearCache)

	cacheBtns.Append(&expBtn.Widget)
	cacheBtns.Append(&clrBtn.Widget)
	cacheRow.AddSuffix(&cacheBtns.Widget)
	h.cacheStatusRow = cacheRow
	grp.Add(&cacheRow.Widget)
	page.Add(grp)
	dlg.Add(page)
}

func buildChannelPrefRow(h *PreferencesDialogHolder, ch models.ChannelInfo) *channelPrefRow {
	hosts := strings.ToLower(strings.Join(ch.Descriptor.AllowedHosts, " "))
	cr := &channelPrefRow{
		pluginID:   ch.PluginID(),
		name:       strings.ToLower(ch.Name()),
		category:   ch.Category,
		hostsLower: hosts,
		isCustom:   ch.IsCustom,
	}
	exp := adw.NewExpanderRow()
	exp.SetTitle(ch.Name())
	mode := "Standard Web"
	if ch.DrmProtected {
		mode = "DRM (Widevine L3)"
	} else if ch.IsCustom {
		mode = "Custom"
	}
	exp.SetSubtitle(fmt.Sprintf("%s · %s", ch.Section, mode))
	cr.row = exp

	// Move up/down reorder buttons.
	upBtn := gtk.NewButtonFromIconName("go-up-symbolic")
	upBtn.AddCssClass("flat")
	upBtn.SetValign(gtk.AlignCenterValue)
	upBtn.SetTooltipText(state.Tr("channels.moveUp", "Move Up"))
	setA11yLabel(upBtn, state.Tr("channels.moveUp", "Move Up")+" "+ch.Name())
	cr.onMoveUp = func(_ gtk.Button) {
		if h.app.ChannelsState != nil {
			_ = h.app.ChannelsState.MoveChannel(cr.pluginID, -1, h.app.Catalog.AllIDs())
			h.mw.RebuildSidebar()
		}
	}
	upBtn.ConnectClicked(&cr.onMoveUp)
	exp.AddSuffix(&upBtn.Widget)

	dnBtn := gtk.NewButtonFromIconName("go-down-symbolic")
	dnBtn.AddCssClass("flat")
	dnBtn.SetValign(gtk.AlignCenterValue)
	dnBtn.SetTooltipText(state.Tr("channels.moveDown", "Move Down"))
	setA11yLabel(dnBtn, state.Tr("channels.moveDown", "Move Down")+" "+ch.Name())
	cr.onMoveDown = func(_ gtk.Button) {
		if h.app.ChannelsState != nil {
			_ = h.app.ChannelsState.MoveChannel(cr.pluginID, 1, h.app.Catalog.AllIDs())
			h.mw.RebuildSidebar()
		}
	}
	dnBtn.ConnectClicked(&cr.onMoveDown)
	exp.AddSuffix(&dnBtn.Widget)

	enRow := adw.NewSwitchRow()
	enRow.SetTitle(state.Tr("a11y.channelToggle", "Show in Sidebar"))
	setA11yLabel(enRow, state.Tr("a11y.channelToggle", "Show in Sidebar")+" "+ch.Name())
	cr.enabledSwitch = enRow
	cr.enabledNotify.watchBool(&enRow.Object, enRow.GetActive, func(active bool) {
		if h.suppressEvents {
			return
		}
		if h.app.ChannelsState != nil {
			_ = h.app.ChannelsState.SetChannelEnabled(cr.pluginID, active)
		}
		_ = h.app.Prefs.SetChannelEnabled(cr.pluginID, active)
		h.mw.RebuildSidebar()
	})
	exp.AddRow(&enRow.Widget)

	pinRow := adw.NewSwitchRow()
	pinRow.SetTitle(state.Tr("channels.pin", "Pin Channel"))
	setA11yLabel(pinRow, state.Tr("channels.pin", "Pin Channel")+" "+ch.Name())
	cr.pinSwitch = pinRow
	cr.pinNotify.watchBool(&pinRow.Object, pinRow.GetActive, func(pinned bool) {
		if h.suppressEvents || h.app.ChannelsState == nil {
			return
		}
		_ = h.app.ChannelsState.SetChannelPinned(cr.pluginID, pinned)
		h.mw.RebuildSidebar()
	})
	exp.AddRow(&pinRow.Widget)

	isoRow := adw.NewSwitchRow()
	isoRow.SetTitle(state.Tr("a11y.channelIsolateToggle", "Use isolated profile"))
	setA11yLabel(isoRow, state.Tr("a11y.channelIsolateToggle", "Use isolated profile")+" "+ch.Name())
	cr.isolatedSwitch = isoRow
	cr.isoNotify.watchBool(&isoRow.Object, isoRow.GetActive, func(isolated bool) {
		if h.suppressEvents {
			return
		}
		_ = h.app.Prefs.SetChannelIsolated(cr.pluginID, isolated)
		h.mw.WebChannel.RebindActiveIfMatches(cr.pluginID)
	})
	exp.AddRow(&isoRow.Widget)

	secRow := adw.NewSwitchRow()
	secRow.SetTitle(state.Tr("a11y.channelSecretToggle", "Secret channel"))
	setA11yLabel(secRow, state.Tr("a11y.channelSecretToggle", "Secret channel")+" "+ch.Name())
	cr.secretSwitch = secRow
	cr.secretNotify.watchBool(&secRow.Object, secRow.GetActive, func(secret bool) {
		if h.suppressEvents {
			return
		}
		if h.app.ChannelsState != nil {
			_ = h.app.ChannelsState.SetChannelSecret(cr.pluginID, secret)
		}
		_ = h.app.Prefs.SetChannelSecret(cr.pluginID, secret)
		h.mw.WebChannel.RebindActiveIfMatches(cr.pluginID)
		h.mw.RebuildSidebar()
	})
	exp.AddRow(&secRow.Widget)

	if ch.IsCustom {
		rmBtn := gtk.NewButtonWithLabel(state.Tr("plugins.remove", "Remove Custom Channel"))
		rmBtn.AddCssClass("destructive-action")
		rmBtn.SetHalign(gtk.AlignStartValue)
		setA11yLabel(rmBtn, state.Tr("plugins.remove", "Remove")+" "+ch.Name())
		cr.onRemove = func(_ gtk.Button) {
			if h.app.ChannelsState == nil {
				return
			}
			_ = h.app.ChannelsState.RemoveCustomChannel(cr.pluginID)
			h.app.Catalog.SyncCustomChannels(h.app.ChannelsState.Snapshot().CustomChannels)
			cr.row.SetVisible(false)
			h.mw.RebuildSidebar()
			h.mw.ShowToast("Removed " + ch.Name())
		}
		rmBtn.ConnectClicked(&cr.onRemove)
		exp.AddRow(&rmBtn.Widget)
	}
	return cr
}

func (h *PreferencesDialogHolder) promptAddCustomChannel() {
	if h.addChanDlg == nil {
		dlg := adw.NewAlertDialog(state.Tr("plugins.addChannelTitle", "Add Streaming Channel"), state.Tr("plugins.addChannelURLHint", "Only https:// URLs are allowed."))
		box := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
		nameEnt := gtk.NewEntry()
		nameEnt.SetPlaceholderText(state.Tr("plugins.addChannelNamePlaceholder", "e.g. Example TV"))
		urlEnt := gtk.NewEntry()
		urlEnt.SetPlaceholderText(state.Tr("plugins.addChannelURLPlaceholder", "https://www.example.com"))
		secChk := gtk.NewCheckButtonWithLabel(state.Tr("plugins.addChannelSecret", "Secret channel"))
		box.Append(&nameEnt.Widget)
		box.Append(&urlEnt.Widget)
		box.Append(&secChk.Widget)
		dlg.SetExtraChild(&box.Widget)
		dlg.AddResponse("cancel", "Cancel")
		dlg.AddResponse("add", state.Tr("plugins.addChannelSubmit", "Add Channel"))
		dlg.SetResponseAppearance("add", adw.ResponseSuggestedValue)
		dlg.SetDefaultResponse("add")
		dlg.SetCloseResponse("cancel")
		h.addChanNameEnt = nameEnt
		h.addChanURLEnt = urlEnt
		h.addChanSecChk = secChk
		h.onAddChannelResp = func(_ adw.AlertDialog, resp string) {
			if resp != "add" || h.app.ChannelsState == nil {
				return
			}
			name := strings.TrimSpace(h.addChanNameEnt.GetText())
			home := strings.TrimSpace(h.addChanURLEnt.GetText())
			if name == "" || !strings.HasPrefix(strings.ToLower(home), "https://") {
				h.mw.ShowToast(state.Tr("plugins.addChannelURLError", "Enter a valid name and https:// URL."))
				return
			}
			slug := strings.Map(func(r rune) rune {
				if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') {
					return r
				}
				return '-'
			}, strings.ToLower(name))
			host := strings.TrimPrefix(strings.ToLower(home), "https://")
			if idx := strings.IndexAny(host, "/?#"); idx >= 0 {
				host = host[:idx]
			}
			desc := coreabi.WebChannelDescriptor{
				ID:           "com.scenaplayer.custom." + strings.Trim(slug, "-"),
				Name:         name,
				HomeURL:      home,
				AllowedHosts: []string{host},
				Category:     "custom",
			}
			validated, err := h.app.ChannelsState.AddCustomChannel(desc, h.app.Catalog.AllIDs(), nil, nil)
			if err != nil {
				h.mw.ShowToast("Add channel failed: " + err.Error())
				return
			}
			if h.addChanSecChk.GetActive() {
				_ = h.app.ChannelsState.SetChannelSecret(validated.ID, true)
			}
			h.app.Catalog.SyncCustomChannels(h.app.ChannelsState.Snapshot().CustomChannels)
			h.mw.RebuildSidebar()
			h.mw.ShowToast("Added channel: " + validated.Name)
		}
		dlg.ConnectResponse(&h.onAddChannelResp)
		h.addChanDlg = dlg
	}
	h.addChanNameEnt.SetText("")
	h.addChanURLEnt.SetText("")
	h.addChanSecChk.SetActive(false)
	h.addChanDlg.Present(&h.mw.Win.Widget)
}

func (h *PreferencesDialogHolder) promptImportChannelJSON() {
	fd := gtk.NewFileDialog()
	fd.SetTitle(state.Tr("plugins.import", "Import plugin.json"))
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := fd.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil || h.app.ChannelsState == nil {
			return
		}
		raw, err := os.ReadFile(f.GetPath())
		if err != nil {
			h.mw.ShowToast("Read failed: " + err.Error())
			return
		}
		var desc coreabi.WebChannelDescriptor
		if err := json.Unmarshal(raw, &desc); err != nil {
			h.mw.ShowToast("Invalid JSON: " + err.Error())
			return
		}
		validated, err := h.app.ChannelsState.AddCustomChannel(desc, h.app.Catalog.AllIDs(), nil, nil)
		if err != nil {
			h.mw.ShowToast("Import rejected: " + err.Error())
			return
		}
		h.app.Catalog.SyncCustomChannels(h.app.ChannelsState.Snapshot().CustomChannels)
		h.mw.RebuildSidebar()
		h.mw.ShowToast("Imported channel: " + validated.Name)
	})
	fd.Open(&h.mw.Win.Window, nil, cb, token)
}

func (h *PreferencesDialogHolder) promptImportIMDbGzip() {
	fd := gtk.NewFileDialog()
	fd.SetTitle("Import IMDb title.ratings.tsv.gz")
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		f, err := fd.OpenFinish(wrapAsyncResult(resPtr))
		if err != nil || f == nil || h.app.Kernel == nil {
			return
		}
		gzPath := f.GetPath()
		outPath := h.app.Prefs.Snapshot().ImdbDatabasePath
		h.mw.ShowToast("Importing IMDb dataset…")
		go func() {
			res, err := h.app.Kernel.ImportIMDbGzip(gzPath, outPath, 1)
			h.app.dispatchUI(func() {
				if err != nil {
					h.mw.ShowToast("IMDb import failed: " + err.Error())
					return
				}
				h.mw.ShowToast(fmt.Sprintf("Imported %d IMDb ratings", res.RowCount))
				h.Refresh()
			})
		}()
	})
	fd.Open(&h.mw.Win.Window, nil, cb, token)
}

func (h *PreferencesDialogHolder) applyChannelFilter() {
	q := h.chanFilterQuery
	cat := h.chanFilterCat
	for _, cr := range h.channelRows {
		catOK := cat == "all" || cr.category == cat || (cat == "custom" && cr.isCustom)
		qOK := q == "" || strings.Contains(cr.name, q) || strings.Contains(cr.pluginID, q) || strings.Contains(cr.hostsLower, q)
		cr.row.SetVisible(catOK && qOK)
	}
}

func (h *PreferencesDialogHolder) Refresh() {
	h.suppressEvents = true
	defer func() { h.suppressEvents = false }()

	snap := h.app.Prefs.Snapshot()
	switch snap.Theme {
	case "light":
		h.themeRow.SetSelected(1)
	case "dark":
		h.themeRow.SetSelected(2)
	default:
		h.themeRow.SetSelected(0)
	}
	h.autoNextRow.SetActive(snap.AutoNextEpisode)
	h.loopRow.SetActive(snap.LoopEnabled)
	h.clearSecExitRow.SetActive(snap.ClearSecretOnExit)
	h.eqEnableRow.SetActive(snap.AudioEQEnabled)
	h.heatDirectorRow.SetActive(snap.HeatDirectorEnabled)
	h.doubanRow.SetActive(snap.DoubanEnabled)

	eqPresets := []string{"flat", "dialogue", "cinema", "music", "bassBoost", "trebleLift", "lateNight"}
	for i, p := range eqPresets {
		if p == snap.AudioEQPreset {
			h.eqPresetRow.SetSelected(uint32(i))
			break
		}
	}
	layouts := []string{"1x2", "2x2", "2x3", "stageRail"}
	for i, l := range layouts {
		if l == snap.WallLayout {
			h.wallLayoutRow.SetSelected(uint32(i))
			break
		}
	}
	speeds := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
	selSpeed := uint32(1)
	for i, sp := range speeds {
		if sp == snap.PlaybackSpeed {
			selSpeed = uint32(i)
			break
		}
	}
	h.speedRow.SetSelected(selSpeed)

	if h.app.ChannelsState != nil {
		masterOn := h.app.ChannelsState.MasterEnabled()
		h.masterChanRow.SetActive(masterOn)
		h.masterBanner.SetVisible(!masterOn)
	}

	h.addFolderRow.SetSubtitle(escMarkup(fmt.Sprintf("%d folder(s) configured", len(snap.LibraryFolders))))
	for {
		child := h.folderRowsBox.GetFirstChild()
		if child == nil {
			break
		}
		h.folderRowsBox.Remove(child)
	}
	h.folderPaths = slices.Clone(snap.LibraryFolders)
	h.folderRowsBox.SetVisible(len(h.folderPaths) > 0)
	for _, f := range h.folderPaths {
		row := adw.NewActionRow()
		row.SetActivatable(true)
		row.SetTitle(baseNameOrFull(f))
		row.SetSubtitle(f)
		rm := gtk.NewImageFromIconName("user-trash-symbolic")
		row.AddSuffix(&rm.Widget)
		h.folderRowsBox.Append(&row.Widget)
	}

	// Extra allowed hosts.
	for {
		child := h.extraHostsBox.GetFirstChild()
		if child == nil {
			break
		}
		h.extraHostsBox.Remove(child)
	}
	h.extraHostItems = nil
	hostSource := snap.ExtraAllowedHosts
	if h.app.ChannelsState != nil {
		hostSource = h.app.ChannelsState.Snapshot().ExtraAllowedHosts
	}
	for pid, hosts := range hostSource {
		for _, host := range hosts {
			h.extraHostItems = append(h.extraHostItems, [2]string{pid, host})
			row := adw.NewActionRow()
			row.SetActivatable(true)
			row.SetTitle(host)
			row.SetSubtitle(pid)
			rm := gtk.NewImageFromIconName("edit-delete-symbolic")
			row.AddSuffix(&rm.Widget)
			h.extraHostsBox.Append(&row.Widget)
		}
	}
	h.extraHostsBox.SetVisible(len(h.extraHostItems) > 0)

	// Widevine status.
	wv := h.app.WidevineStatus()
	if wv.Found {
		ver := wv.Version
		if ver == "" {
			ver = "unknown version"
		}
		h.wvSummaryRow.SetTitle(escMarkup(state.Tr("settings.widevineDetected", "Widevine CDM Detected")))
		h.wvSummaryRow.SetSubtitle(escMarkup(fmt.Sprintf("%s · %s · %s", wv.Source, ver, wv.Security)))
		h.wvRow.SetTitle(escMarkup(state.Tr("settings.widevineDetected", "Widevine CDM Detected")))
		h.wvRow.SetSubtitle(escMarkup(fmt.Sprintf("%s · %s · %s", wv.Source, ver, wv.Security)))
	} else {
		h.wvSummaryRow.SetTitle(escMarkup(state.Tr("settings.widevineNotConfigured", "Widevine CDM Not Configured")))
		h.wvSummaryRow.SetSubtitle(escMarkup(state.Tr("settings.drmNoBundledNote", "Zero bundled DRM binaries — runtime discovery only or Open in Browser fallback")))
		h.wvRow.SetTitle(escMarkup(state.Tr("settings.widevineNotConfigured", "Widevine CDM Not Configured")))
		h.wvRow.SetSubtitle(escMarkup(state.Tr("settings.widevineBlockedNote", "DRM channels offer Open in System Browser until a local CDM is configured.")))
	}

	// IMDb + Cache status.
	if h.app.Kernel != nil {
		if st, err := h.app.Kernel.GetIMDbStatus(snap.ImdbDatabasePath); err == nil && st.Exists {
			h.imdbStatusRow.SetSubtitle(fmt.Sprintf("%d ratings · %s", st.RowCount, snap.ImdbDatabasePath))
		} else {
			h.imdbStatusRow.SetSubtitle("Not imported yet (" + snap.ImdbDatabasePath + ")")
		}
		if h.app.RatingsCacheHandle != "" {
			if pins, err := h.app.Kernel.ListRatingsPins(h.app.RatingsCacheHandle); err == nil {
				h.cacheStatusRow.SetSubtitle(fmt.Sprintf("%d manual pin(s) stored in SQLite cache", len(pins)))
			}
		}
	}

	for _, cr := range h.channelRows {
		cr.enabledSwitch.SetActive(h.app.IsChannelEnabled(cr.pluginID))
		cr.isolatedSwitch.SetActive(h.app.Prefs.IsChannelIsolated(cr.pluginID))
		cr.secretSwitch.SetActive(h.app.IsChannelSecret(cr.pluginID))
		if h.app.ChannelsState != nil {
			cr.pinSwitch.SetActive(h.app.ChannelsState.IsChannelPinned(cr.pluginID))
		}
	}
	h.applyChannelFilter()
}
