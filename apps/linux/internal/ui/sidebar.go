package ui

import (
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

func NewSidebarView(channels []models.ChannelInfo, isEnabled func(string) bool, onSelect func(models.Route)) *SidebarView {
	sv := &SidebarView{
		onSelect: onSelect,
	}

	root := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	sv.Root = root

	scroller := gtk.NewScrolledWindow()
	scroller.SetVexpand(true)
	scroller.SetPolicy(gtk.PolicyNeverValue, gtk.PolicyAutomaticValue)

	list := gtk.NewListBox()
	list.AddCssClass("navigation-sidebar")
	list.SetSelectionMode(gtk.SelectionSingleValue)
	sv.ListBox = list

	sv.Rebuild(channels, isEnabled)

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

	sv.appendHeader(state.Tr("nav.library", "LIBRARY"))
	sv.appendNavRow(state.Tr("nav.recentlyWatched", "Recently Enjoyed"), "document-open-recent-symbolic", models.Route{Kind: "recently-enjoyed"})
	sv.appendNavRow(state.Tr("nav.nowPlaying", "Cinema Player"), "media-playback-start-symbolic", models.Route{Kind: "cinema"})
	sv.appendNavRow(state.Tr("nav.localMedia", "Local Media"), "folder-videos-symbolic", models.Route{Kind: "local-media"})
	sv.appendNavRow(state.Tr("nav.videoWall", "Video Wall"), "view-grid-symbolic", models.Route{Kind: "videowall"})
	sv.appendNavRow(state.Tr("nav.podcasts", "Podcasts"), "audio-input-microphone-symbolic", models.Route{Kind: "podcasts"})

	sv.appendChannelsSection(state.Tr("nav.sectionVideo", "WATCHING"), channels, models.SectionWatching, isEnabled)
	sv.appendChannelsSection(state.Tr("nav.sectionAudio", "LISTENING"), channels, models.SectionListening, isEnabled)
	sv.appendChannelsSection(state.Tr("nav.sectionReading", "READING"), channels, models.SectionReading, isEnabled)
}

func (sv *SidebarView) appendChannelsSection(title string, channels []models.ChannelInfo, sec models.ChannelSection, isEnabled func(string) bool) {
	shown := 0
	for _, ch := range channels {
		if ch.Section != sec {
			continue
		}
		if isEnabled != nil && !isEnabled(ch.PluginID()) {
			continue
		}
		if shown == 0 {
			sv.appendHeader(title)
		}
		icon := ch.IconName
		if icon == "" {
			icon = "applications-multimedia-symbolic"
		}
		sv.appendNavRow(ch.Name(), icon, models.Route{Kind: "channel", ChannelID: ch.Slug})
		shown++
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
