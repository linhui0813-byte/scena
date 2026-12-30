package ui

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/cefclient"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type channelPrefRow struct {
	pluginID       string
	row            *adw.ExpanderRow
	enabledSwitch  *adw.SwitchRow
	isolatedSwitch *adw.SwitchRow
	secretSwitch   *adw.SwitchRow
	enabledNotify  notifySlot
	isoNotify      notifySlot
	secretNotify   notifySlot
}

// PreferencesDialogHolder owns a SINGLE lazily-built AdwPreferencesDialog and all signal callbacks
// so opening Preferences repeatedly NEVER leaks purego callback slots (P0-3).
type PreferencesDialogHolder struct {
	Dialog         *adw.PreferencesDialog
	app            *AppController
	mw             *MainWindow
	suppressEvents bool

	themeRow        *adw.ComboRow
	addFolderRow    *adw.ActionRow
	folderRowsBox   *gtk.ListBox
	folderPaths     []string
	wvSummaryRow    *adw.ActionRow
	wvRow           *adw.ActionRow
	autoNextRow     *adw.SwitchRow
	loopRow         *adw.SwitchRow
	speedRow        *adw.ComboRow
	clearSecExitRow *adw.SwitchRow
	extraHostsBox   *gtk.ListBox
	extraHostItems  [][2]string
	channelRows     []*channelPrefRow

	themeNotify        notifySlot
	autoNextNotify     notifySlot
	loopNotify         notifySlot
	speedNotify        notifySlot
	clearSecExitNotify notifySlot
	onAddFolder        func(gtk.Button)
	onChooseWV         func(gtk.Button)
	onResetShared      func(gtk.Button)
	onFolderRemove     func(gtk.ListBox, uintptr)
	onExtraHostRevoke  func(gtk.ListBox, uintptr)
}

func NewPreferencesDialogHolder(appCtrl *AppController, mw *MainWindow) *PreferencesDialogHolder {
	h := &PreferencesDialogHolder{app: appCtrl, mw: mw}
	dlg := adw.NewPreferencesDialog()
	dlg.SetTitle(state.Tr("nav.settings", "Preferences"))
	dlg.SetSearchEnabled(true)
	h.Dialog = dlg

	snap := appCtrl.Prefs.Snapshot()

	// Page 1: General & Library
	genPage := adw.NewPreferencesPage()
	genPage.SetTitle("General")
	genPage.SetIconName("preferences-system-symbolic")

	appearGrp := adw.NewPreferencesGroup()
	appearGrp.SetTitle("Appearance")
	appearGrp.SetDescription("Synchronized with GNOME Settings via AdwStyleManager and CEF WebChannels.")
	themeRow := adw.NewComboRow()
	themeRow.SetTitle("Color Scheme")
	themeRow.SetSubtitle("Apply System, Light, or Dark Adwaita style immediately")
	themeRow.SetModel(gtk.NewStringList([]string{"System", "Light", "Dark"}))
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
		if err := appCtrl.Prefs.Update(func(p *models.Preferences) { p.Theme = mode }); err != nil {
			mw.ShowToast("Failed to save theme: " + err.Error())
			return
		}
		appCtrl.ApplyTheme(mode)
	})
	appearGrp.Add(&themeRow.Widget)
	genPage.Add(appearGrp)

	libGrp := adw.NewPreferencesGroup()
	libGrp.SetTitle("Library Folders")
	libGrp.SetDescription("Folders scanned asynchronously with Rust filename and Kodi/Plex NFO parsers.")
	addFolderRow := adw.NewActionRow()
	addFolderRow.SetTitle(state.Tr("action.addFolder", "Add Local Media Folder"))
	addBtn := gtk.NewButtonWithLabel(state.Tr("action.addFolder", "Add Folder…"))
	addBtn.AddCssClass("suggested-action")
	addBtn.SetValign(gtk.AlignCenterValue)
	h.onAddFolder = func(_ gtk.Button) {
		fd := gtk.NewFileDialog()
		fd.SetTitle("Select Library Folder")
		cb, token := registerAsyncCallback(func(resPtr uintptr) {
			f, err := fd.SelectFolderFinish(wrapAsyncResult(resPtr))
			if err != nil || f == nil {
				return
			}
			folder := f.GetPath()
			if folder == "" {
				return
			}
			if err := appCtrl.Prefs.Update(func(p *models.Preferences) {
				if !slices.Contains(p.LibraryFolders, folder) {
					p.LibraryFolders = append(p.LibraryFolders, folder)
				}
			}); err != nil {
				mw.ShowToast("Failed to save library folder: " + err.Error())
				return
			}
			h.Refresh()
			mw.LocalMedia.Refresh()
		})
		fd.SelectFolder(&mw.Win.Window, nil, cb, token)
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
		mw.ConfirmDestructive(
			state.Tr("library.removeFolderTitle", "Remove Library Folder?"),
			"Stop scanning "+target+"?",
			state.Tr("library.removeFolderButton", "Remove"),
			func() {
				if err := appCtrl.Prefs.RemoveLibraryFolder(target); err != nil {
					mw.ShowToast("Failed to remove folder: " + err.Error())
					return
				}
				h.Refresh()
				mw.LocalMedia.Refresh()
			},
		)
	}
	folderRowsBox.ConnectRowActivated(&h.onFolderRemove)
	libGrp.Add(&folderRowsBox.Widget)
	h.folderRowsBox = folderRowsBox
	genPage.Add(libGrp)

	ratingsGrp := adw.NewPreferencesGroup()
	ratingsGrp.SetTitle("Ratings &amp; Enrichment")
	ratingsGrp.SetDescription("Offline IMDb SQLite stays local. External Douban lookup is opt-in and disabled by default.")
	doubanRow := adw.NewSwitchRow()
	doubanRow.SetTitle("Enable Douban Ratings Lookup")
	doubanRow.SetSubtitle("Coming soon on Linux — disabled (off by default)")
	doubanRow.SetActive(false)
	doubanRow.SetSensitive(false)
	ratingsGrp.Add(&doubanRow.Widget)
	genPage.Add(ratingsGrp)

	wvSummaryGrp := adw.NewPreferencesGroup()
	wvSummaryGrp.SetTitle("DRM Runtime Status")
	wvSummaryRow := adw.NewActionRow()
	h.wvSummaryRow = wvSummaryRow
	wvSummaryGrp.Add(&wvSummaryRow.Widget)
	genPage.Add(wvSummaryGrp)
	dlg.Add(genPage)

	// Page 2: Playback
	playPage := adw.NewPreferencesPage()
	playPage.SetTitle("Playback")
	playPage.SetIconName("media-playback-start-symbolic")

	playGrp := adw.NewPreferencesGroup()
	playGrp.SetTitle("Cinema Player (libmpv)")
	playGrp.SetDescription("Hardware decode uses auto-safe with automatic software fallback.")

	autoNextRow := adw.NewSwitchRow()
	autoNextRow.SetTitle("Auto-Next Episode")
	autoNextRow.SetSubtitle("Advance automatically when an episode finishes")
	h.autoNextRow = autoNextRow
	h.autoNextNotify.watchBool(&autoNextRow.Object, autoNextRow.GetActive, func(v bool) {
		if h.suppressEvents {
			return
		}
		if err := appCtrl.Prefs.Update(func(p *models.Preferences) { p.AutoNextEpisode = v }); err != nil {
			mw.ShowToast("Failed to save auto-next: " + err.Error())
		}
	})
	playGrp.Add(&autoNextRow.Widget)

	loopRow := adw.NewSwitchRow()
	loopRow.SetTitle("Loop Active Media")
	loopRow.SetSubtitle("Continuously repeat the current video or episode")
	h.loopRow = loopRow
	h.loopNotify.watchBool(&loopRow.Object, loopRow.GetActive, func(v bool) {
		if h.suppressEvents {
			return
		}
		if err := appCtrl.Prefs.Update(func(p *models.Preferences) { p.LoopEnabled = v }); err != nil {
			mw.ShowToast("Failed to save loop setting: " + err.Error())
			return
		}
		mw.Cinema.SetLoop(v)
	})
	playGrp.Add(&loopRow.Widget)

	speeds := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
	speedRow := adw.NewComboRow()
	speedRow.SetTitle("Default Playback Speed")
	speedRow.SetModel(gtk.NewStringList([]string{"0.75x", "1.0x (Normal)", "1.25x", "1.5x", "2.0x"}))
	h.speedRow = speedRow
	h.speedNotify.watchUint(&speedRow.Object, speedRow.GetSelected, func(sel uint32) {
		if h.suppressEvents {
			return
		}
		idx := int(sel)
		if idx >= 0 && idx < len(speeds) {
			sp := speeds[idx]
			if err := appCtrl.Prefs.Update(func(p *models.Preferences) { p.PlaybackSpeed = sp }); err != nil {
				mw.ShowToast("Failed to save playback speed: " + err.Error())
				return
			}
			mw.Cinema.SetSpeed(sp)
		}
	})
	playGrp.Add(&speedRow.Widget)
	playPage.Add(playGrp)
	dlg.Add(playPage)

	// Page 3: Channels, Profiles & DRM
	chanPage := adw.NewPreferencesPage()
	chanPage.SetTitle("Channels")
	chanPage.SetIconName("applications-multimedia-symbolic")

	profileGrp := adw.NewPreferencesGroup()
	profileGrp.SetTitle("Unified Shared Profile")
	profileGrp.SetDescription("Standard channels share one persistent Default profile for seamless SSO. Secret channels share one isolated Secret profile.")

	clearSecRow := adw.NewSwitchRow()
	clearSecRow.SetTitle("Clear Secret Profile on Exit")
	clearSecRow.SetSubtitle("Wipe the isolated Secret profile cache directory when Scena closes")
	h.clearSecExitRow = clearSecRow
	h.clearSecExitNotify.watchBool(&clearSecRow.Object, clearSecRow.GetActive, func(v bool) {
		if h.suppressEvents {
			return
		}
		if err := appCtrl.Prefs.Update(func(p *models.Preferences) { p.ClearSecretOnExit = v }); err != nil {
			mw.ShowToast("Failed to save privacy option: " + err.Error())
		}
	})
	profileGrp.Add(&clearSecRow.Widget)

	resetSharedRow := adw.NewActionRow()
	resetSharedRow.SetTitle("Reset Shared Default Profile")
	resetSharedRow.SetSubtitle("Signs out all non-isolated channels sharing the Default profile")
	resetBtn := gtk.NewButtonWithLabel("Reset…")
	resetBtn.AddCssClass("destructive-action")
	resetBtn.SetValign(gtk.AlignCenterValue)
	h.onResetShared = func(_ gtk.Button) {
		mw.ConfirmDestructive(
			"Reset Shared Default Profile?",
			"This deletes cookies and cached logins for all channels using the shared Default profile.",
			"Reset Profile",
			func() {
				// ShutdownClient closes ONLY the CEF helper without stopping pumpTimerID.
				mw.WebChannel.ShutdownClient()
				defDir := filepath.Join(appCtrl.Prefs.WebChannelsRoot(), appCtrl.Catalog.DefaultProfileUUID)
				if err := os.RemoveAll(defDir); err != nil {
					mw.ShowToast("Failed to reset profile: " + err.Error())
					return
				}
				mw.ShowToast("Shared Default profile reset")
			},
		)
	}
	resetBtn.ConnectClicked(&h.onResetShared)
	resetSharedRow.AddSuffix(&resetBtn.Widget)
	profileGrp.Add(&resetSharedRow.Widget)
	chanPage.Add(profileGrp)

	wvGrp := adw.NewPreferencesGroup()
	wvGrp.SetTitle("Widevine CDM (Runtime Discovery)")
	wvGrp.SetDescription("Scena never bundles or downloads proprietary Widevine binaries. Point to a user-installed CDM or use Open in Browser.")
	wvRow := adw.NewActionRow()
	chooseWV := gtk.NewButtonWithLabel("Choose Path…")
	chooseWV.SetValign(gtk.AlignCenterValue)
	h.onChooseWV = func(_ gtk.Button) {
		fd := gtk.NewFileDialog()
		fd.SetTitle("Select WidevineCdm Directory")
		cb, token := registerAsyncCallback(func(resPtr uintptr) {
			f, err := fd.SelectFolderFinish(wrapAsyncResult(resPtr))
			if err != nil || f == nil {
				return
			}
			chosen := f.GetPath()
			if chosen == "" {
				return
			}
			if err := appCtrl.Prefs.Update(func(p *models.Preferences) { p.WidevineCDMPath = chosen }); err != nil {
				mw.ShowToast("Failed to save Widevine CDM path: " + err.Error())
				return
			}
			h.Refresh()
			mw.WebChannel.RefreshWidevineBanner()
		})
		fd.SelectFolder(&mw.Win.Window, nil, cb, token)
	}
	chooseWV.ConnectClicked(&h.onChooseWV)
	wvRow.AddSuffix(&chooseWV.Widget)
	wvGrp.Add(&wvRow.Widget)
	h.wvRow = wvRow
	chanPage.Add(wvGrp)

	extraGrp := adw.NewPreferencesGroup()
	extraGrp.SetTitle("Extra Allowed Hosts")
	extraGrp.SetDescription("Click any user-approved host to revoke it.")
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
		if err := appCtrl.Prefs.RemoveExtraAllowedHost(pair[0], pair[1]); err != nil {
			mw.ShowToast("Failed to revoke host: " + err.Error())
			return
		}
		mw.WebChannel.RebindActiveIfMatches(pair[0])
		h.Refresh()
		mw.ShowToast("Revoked host: " + pair[1])
	}
	extraBox.ConnectRowActivated(&h.onExtraHostRevoke)
	extraGrp.Add(&extraBox.Widget)
	h.extraHostsBox = extraBox
	chanPage.Add(extraGrp)

	listGrp := adw.NewPreferencesGroup()
	listGrp.SetTitle(fmt.Sprintf("Streaming Channels (%d validated)", len(appCtrl.Catalog.Channels)))
	listGrp.SetDescription("Toggle sidebar visibility, isolated profile override, and secret mode per channel.")
	for _, ch := range appCtrl.Catalog.Channels {
		cr := buildChannelPrefRow(h, ch)
		h.channelRows = append(h.channelRows, cr)
		listGrp.Add(&cr.row.Widget)
	}
	chanPage.Add(listGrp)
	dlg.Add(chanPage)

	// Page 4: Diagnostics
	diagPage := adw.NewPreferencesPage()
	diagPage.SetTitle("Diagnostics")
	diagPage.SetIconName("dialog-information-symbolic")

	diagGrp := adw.NewPreferencesGroup()
	diagGrp.SetTitle("Runtime &amp; Core ABI")

	coreRow := adw.NewActionRow()
	coreRow.SetTitle("Rust Core Kernel (cabi-bytes)")
	if appCtrl.Kernel != nil {
		coreRow.SetSubtitle(fmt.Sprintf("Connected · ABI v%d · %s", appCtrl.Kernel.ABIVersion(), appCtrl.Kernel.ResolvedPath()))
	} else {
		coreRow.SetSubtitle("Unavailable (fail-closed) · " + appCtrl.KernelError())
	}
	diagGrp.Add(&coreRow.Widget)

	cefRow := adw.NewActionRow()
	cefRow.SetTitle("CEF Helper Subprocess")
	if bin := cefclient.ResolveHelperBinary(); bin != "" {
		cefRow.SetSubtitle(bin)
	} else {
		cefRow.SetSubtitle("Not built yet (run scripts/build-linux.sh with CEF_ROOT)")
	}
	diagGrp.Add(&cefRow.Widget)

	cfgRow := adw.NewActionRow()
	cfgRow.SetTitle("Config Directory")
	cfgRow.SetSubtitle(appCtrl.Prefs.ConfigDir())
	diagGrp.Add(&cfgRow.Widget)

	dataRow := adw.NewActionRow()
	dataRow.SetTitle("WebChannels Profile Directory")
	dataRow.SetSubtitle(appCtrl.Prefs.WebChannelsRoot())
	diagGrp.Add(&dataRow.Widget)

	_ = snap
	diagPage.Add(diagGrp)
	dlg.Add(diagPage)

	h.Refresh()
	return h
}

func buildChannelPrefRow(h *PreferencesDialogHolder, ch models.ChannelInfo) *channelPrefRow {
	cr := &channelPrefRow{pluginID: ch.PluginID()}
	exp := adw.NewExpanderRow()
	exp.SetTitle(ch.Name())
	mode := "Standard Web"
	if ch.DrmProtected {
		mode = "DRM (Widevine L3)"
	}
	exp.SetSubtitle(fmt.Sprintf("%s · %s", ch.Section, mode))
	cr.row = exp

	enRow := adw.NewSwitchRow()
	enRow.SetTitle("Show in Sidebar")
	cr.enabledSwitch = enRow
	cr.enabledNotify.watchBool(&enRow.Object, enRow.GetActive, func(active bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.SetChannelEnabled(cr.pluginID, active); err != nil {
			h.mw.ShowToast("Failed to save channel setting: " + err.Error())
			return
		}
		h.mw.RebuildSidebar()
	})
	exp.AddRow(&enRow.Widget)

	isoRow := adw.NewSwitchRow()
	isoRow.SetTitle("Use isolated profile")
	isoRow.SetSubtitle("Store cookies separately from the shared Default SSO profile")
	cr.isolatedSwitch = isoRow
	cr.isoNotify.watchBool(&isoRow.Object, isoRow.GetActive, func(isolated bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.SetChannelIsolated(cr.pluginID, isolated); err != nil {
			h.mw.ShowToast("Failed to save profile override: " + err.Error())
			return
		}
		h.mw.WebChannel.RebindActiveIfMatches(cr.pluginID)
		h.mw.ShowToast("Profile override updated for " + ch.Name())
	})
	exp.AddRow(&isoRow.Widget)

	secRow := adw.NewSwitchRow()
	secRow.SetTitle("Secret channel")
	secRow.SetSubtitle("Uses isolated Secret profile and omits watch history")
	cr.secretSwitch = secRow
	cr.secretNotify.watchBool(&secRow.Object, secRow.GetActive, func(secret bool) {
		if h.suppressEvents {
			return
		}
		if err := h.app.Prefs.SetChannelSecret(cr.pluginID, secret); err != nil {
			h.mw.ShowToast("Failed to save secret flag: " + err.Error())
			return
		}
		h.mw.WebChannel.RebindActiveIfMatches(cr.pluginID)
	})
	exp.AddRow(&secRow.Widget)

	return cr
}

// Refresh synchronizes all widgets with latest store state without reallocating purego callbacks.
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

	speeds := []float64{0.75, 1.0, 1.25, 1.5, 2.0}
	selSpeed := uint32(1)
	for i, sp := range speeds {
		if sp == snap.PlaybackSpeed {
			selSpeed = uint32(i)
			break
		}
	}
	h.speedRow.SetSelected(selSpeed)

	// Library folders list.
	h.addFolderRow.SetSubtitle(fmt.Sprintf("%d folder(s) configured", len(snap.LibraryFolders)))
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

	// Extra allowed hosts list.
	for {
		child := h.extraHostsBox.GetFirstChild()
		if child == nil {
			break
		}
		h.extraHostsBox.Remove(child)
	}
	h.extraHostItems = nil
	for pid, hosts := range snap.ExtraAllowedHosts {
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
		h.wvSummaryRow.SetTitle("Widevine CDM Detected")
		h.wvSummaryRow.SetSubtitle(fmt.Sprintf("%s · %s · %s", wv.Source, ver, wv.Security))
		h.wvRow.SetTitle("Widevine CDM Detected")
		h.wvRow.SetSubtitle(fmt.Sprintf("%s · %s · %s", wv.Source, ver, wv.Security))
	} else {
		h.wvSummaryRow.SetTitle("Widevine CDM Not Configured")
		h.wvSummaryRow.SetSubtitle("Zero bundled DRM binaries — runtime discovery only or Open in Browser fallback")
		h.wvRow.SetTitle("Widevine CDM Not Configured")
		h.wvRow.SetSubtitle("DRM channels offer Open in System Browser until a local CDM is configured.")
	}

	for _, cr := range h.channelRows {
		cr.enabledSwitch.SetActive(h.app.Prefs.IsChannelEnabled(cr.pluginID))
		cr.isolatedSwitch.SetActive(h.app.Prefs.IsChannelIsolated(cr.pluginID))
		cr.secretSwitch.SetActive(h.app.Prefs.IsChannelSecret(cr.pluginID))
	}
}
