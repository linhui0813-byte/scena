package ui

import (
	"slices"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type sidebarItem struct {
	route models.Route
	label string
	icon  string
}

type SidebarView struct {
	Root         *gtk.Box
	ListBox      *gtk.ListBox
	items        []sidebarItem
	onSelect     func(models.Route)
	rowSelected  func(gtk.ListBox, uintptr)
	suppressEmit bool
}

// SidebarFilterOptions configures pinned, secret, and master visibility in the sidebar.
type SidebarFilterOptions struct {
	MasterEnabled  bool
	PinnedIDs      []string
	IsVisible      func(string) bool
	IsSecret       func(string) bool
	SecretRevealed bool
}

func NewSidebarView(channels []models.ChannelInfo, isEnabled func(string) bool, onSelect func(models.Route)) *SidebarView {
	sv := &SidebarView{onSelect: onSelect}
	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	sv.Root = root

	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	scroller.SetPolicy(gtk.PolicyNeverValue, gtk.PolicyAutomaticValue)

	list := gtk.NewListBox()
	list.AddCssClass("navigation-sidebar")
	list.SetSelectionMode(gtk.SelectionSingleValue)
	setA11yLabel(list, state.Tr("a11y.mainNavigation", "Main Navigation"))
	sv.ListBox = list

	sv.RebuildWithOptions(channels, SidebarFilterOptions{
		MasterEnabled: true,
		IsVisible:     isEnabled,
	})

	sv.rowSelected = func(_ gtk.ListBox, rowPtr uintptr) {
		if sv.suppressEmit || rowPtr == 0 {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(sv.items) {
			return
		}
		it := sv.items[idx]
		if it.route.Kind == "" {
			return
		}
		if sv.onSelect != nil {
			sv.onSelect(it.route)
		}
	}
	list.ConnectRowSelected(&sv.rowSelected)

	scroller.SetChild(&list.Widget)
	root.Append(&scroller.Widget)
	return sv
}

func (sv *SidebarView) Rebuild(channels []models.ChannelInfo, isEnabled func(string) bool) {
	sv.RebuildWithOptions(channels, SidebarFilterOptions{
		MasterEnabled: true,
		IsVisible:     isEnabled,
	})
}

func (sv *SidebarView) RebuildWithOptions(channels []models.ChannelInfo, opts SidebarFilterOptions) {
	sv.suppressEmit = true
	defer func() { sv.suppressEmit = false }()

	for {
		child := sv.ListBox.GetFirstChild()
		if child == nil {
			break
		}
		sv.ListBox.Remove(child)
	}
	sv.items = nil

	sv.appendHeader(strings.ToUpper(state.Tr("nav.library", "LIBRARY")))
	sv.appendNavRow(state.Tr("nav.recentlyWatched", "Recently Enjoyed"), "document-open-recent-symbolic", models.Route{Kind: "recently-enjoyed"})
	sv.appendNavRow(state.Tr("nav.nowPlaying", "Cinema Player"), "media-playback-start-symbolic", models.Route{Kind: "cinema"})
	sv.appendNavRow(state.Tr("nav.localMedia", "Local Media"), "folder-videos-symbolic", models.Route{Kind: "local-media"})

	// Pinned channels section (when MasterEnabled and pins exist).
	if opts.MasterEnabled && len(opts.PinnedIDs) > 0 {
		shown := 0
		for _, pid := range opts.PinnedIDs {
			for _, ch := range channels {
				if ch.PluginID() != pid {
					continue
				}
				if opts.IsVisible != nil && !opts.IsVisible(ch.PluginID()) {
					continue
				}
				if shown == 0 {
					sv.appendHeader(strings.ToUpper(state.Tr("nav.pinned", "PINNED")))
				}
				sv.appendNavRow(ch.Name(), channelSymbolIconName(ch), models.Route{Kind: "channel", ChannelID: ch.Slug})
				shown++
			}
		}
	}

	// SECRET section (visible ONLY when revealed via Ctrl+Alt+Shift+H; placed right below Pinned for immediate access).
	if opts.MasterEnabled && opts.SecretRevealed {
		shown := 0
		for _, ch := range channels {
			if opts.IsSecret == nil || !opts.IsSecret(ch.PluginID()) {
				continue
			}
			if opts.IsVisible != nil && !opts.IsVisible(ch.PluginID()) {
				continue
			}
			if shown == 0 {
				sv.appendHeader(strings.ToUpper(state.Tr("nav.sectionSecret", "SECRET")))
			}
			sv.appendNavRow(ch.Name(), channelSymbolIconName(ch), models.Route{Kind: "channel", ChannelID: ch.Slug})
			shown++
		}
	}

	// WATCHING: Video Wall + watching channels.
	sv.appendHeader(strings.ToUpper(state.Tr("nav.sectionVideo", "WATCHING")))
	sv.appendNavRow(state.Tr("nav.tubeWall", "Video Wall"), "view-grid-symbolic", models.Route{Kind: "videowall"})
	if opts.MasterEnabled {
		sv.appendFilteredChannels(channels, models.SectionWatching, opts, false)
	}

	// LISTENING: Podcasts + listening channels.
	sv.appendHeader(strings.ToUpper(state.Tr("nav.sectionAudio", "LISTENING")))
	sv.appendNavRow(state.Tr("nav.podcasts", "Podcasts"), "audio-input-microphone-symbolic", models.Route{Kind: "podcasts"})
	if opts.MasterEnabled {
		sv.appendFilteredChannels(channels, models.SectionListening, opts, false)
	}

	// READING: reading channels (only if any visible).
	if opts.MasterEnabled {
		if sv.countFilteredChannels(channels, models.SectionReading, opts, false) > 0 {
			sv.appendHeader(strings.ToUpper(state.Tr("nav.sectionReading", "READING")))
			sv.appendFilteredChannels(channels, models.SectionReading, opts, false)
		}
	}
}

func channelIcon(ch models.ChannelInfo) string {
	return channelSymbolIconName(ch)
}

func (sv *SidebarView) countFilteredChannels(channels []models.ChannelInfo, sec models.ChannelSection, opts SidebarFilterOptions, onlySecret bool) int {
	n := 0
	for _, ch := range channels {
		if ch.Section != sec {
			continue
		}
		if opts.IsVisible != nil && !opts.IsVisible(ch.PluginID()) {
			continue
		}
		isSec := opts.IsSecret != nil && opts.IsSecret(ch.PluginID())
		if isSec != onlySecret {
			continue
		}
		if !onlySecret && slices.Contains(opts.PinnedIDs, ch.PluginID()) {
			continue
		}
		n++
	}
	return n
}

func (sv *SidebarView) appendFilteredChannels(channels []models.ChannelInfo, sec models.ChannelSection, opts SidebarFilterOptions, onlySecret bool) {
	for _, ch := range channels {
		if ch.Section != sec {
			continue
		}
		if opts.IsVisible != nil && !opts.IsVisible(ch.PluginID()) {
			continue
		}
		isSec := opts.IsSecret != nil && opts.IsSecret(ch.PluginID())
		if isSec != onlySecret {
			continue
		}
		if !onlySecret && slices.Contains(opts.PinnedIDs, ch.PluginID()) {
			continue
		}
		sv.appendNavRow(ch.Name(), channelIcon(ch), models.Route{Kind: "channel", ChannelID: ch.Slug})
	}
}

func (sv *SidebarView) appendHeader(label string) {
	row := gtk.NewListBoxRow()
	row.SetSelectable(false)
	row.SetActivatable(false)
	lbl := gtk.NewLabel(label)
	lbl.SetXalign(0)
	lbl.AddCssClass("scena-section-label")
	row.SetChild(&lbl.Widget)
	sv.ListBox.Append(&row.Widget)
	sv.items = append(sv.items, sidebarItem{label: label})
}

func (sv *SidebarView) appendNavRow(label, iconName string, route models.Route) {
	row := gtk.NewListBoxRow()
	setA11yLabel(row, label)
	box := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceSM)
	box.AddCssClass("scena-sidebar-row")
	img := gtk.NewImageFromIconName(iconName)
	lbl := gtk.NewLabel(label)
	lbl.SetXalign(0)
	lbl.SetEllipsize(pango.EllipsizeEndValue)
	lbl.SetHexpand(true)
	box.Append(&img.Widget)
	box.Append(&lbl.Widget)
	row.SetChild(&box.Widget)
	sv.ListBox.Append(&row.Widget)
	sv.items = append(sv.items, sidebarItem{route: route, label: label, icon: iconName})
}

func (sv *SidebarView) SelectRoute(route models.Route) {
	sv.suppressEmit = true
	defer func() { sv.suppressEmit = false }()
	for i, it := range sv.items {
		if it.route.Kind == route.Kind && it.route.ChannelID == route.ChannelID {
			if row := sv.ListBox.GetRowAtIndex(int32(i)); row != nil {
				sv.ListBox.SelectRow(row)
			}
			return
		}
	}
}
