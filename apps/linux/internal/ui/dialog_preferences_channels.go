package ui

import (
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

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
