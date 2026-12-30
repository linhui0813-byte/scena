package ui

import (
	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type shortcutEntry struct {
	keys string
	desc string
}

type shortcutGroupSpec struct {
	title string
	items []shortcutEntry
}

// ShowShortcutsDialog presents a categorized keyboard shortcuts dialog (safe on Adwaita 1.5+).
func (mw *MainWindow) ShowShortcutsDialog() {
	if mw.shortcutsDlg == nil {
		dlg := adw.NewDialog()
		dlg.SetTitle(state.Tr("shortcuts.title", "Keyboard Shortcuts"))
		dlg.SetContentWidth(700)
		dlg.SetContentHeight(680)

		tv := adw.NewToolbarView()
		hb := adw.NewHeaderBar()
		tv.AddTopBar(&hb.Widget)

		scroll := gtk.NewScrolledWindow()
		scroll.SetPolicy(gtk.PolicyNeverValue, gtk.PolicyAutomaticValue)

		clamp := adw.NewClamp()
		clamp.SetMaximumSize(580)
		clamp.SetMarginTop(SpaceMD)
		clamp.SetMarginBottom(SpaceLG)
		clamp.SetMarginStart(SpaceMD)
		clamp.SetMarginEnd(SpaceMD)

		body := gtk.NewBox(gtk.OrientationVerticalValue, SpaceLG)
		groups := []shortcutGroupSpec{
			{
				title: "Navigation",
				items: []shortcutEntry{
					{"Ctrl+1", "Recently Enjoyed"},
					{"Ctrl+2", "Cinema Player"},
					{"Ctrl+3", "Local Media"},
					{"Ctrl+4", "Video Wall"},
					{"Ctrl+5", "Podcasts"},
					{"Ctrl+6–9", "Pinned Channels"},
					{"Ctrl+O", "Open Local Media File…"},
					{"Ctrl+,", "Preferences"},
					{"Ctrl+/", "Show Keyboard Shortcuts"},
					{"Ctrl+Alt+Shift+H", "Reveal / Hide Secret Channels"},
				},
			},
			{
				title: "Cinema Playback",
				items: []shortcutEntry{
					{"Space", "Play / Pause"},
					{"← / →", "Seek ±10 seconds"},
					{"Shift+← / →", "Seek ±30 seconds"},
					{"[ / ]", "Decrease / Increase Speed"},
					{"M", "Mute / Unmute"},
					{"F", "Toggle Fullscreen"},
					{"Ctrl+I", "Toggle Cinema Inspector"},
					{"A / B / \\", "Set Loop A / Loop B / Clear A–B Loop"},
				},
			},
			{
				title: "Video Wall",
				items: []shortcutEntry{
					{"Space", "Play / Pause Active Wall"},
					{"N", "Send Next Tile to Stage"},
					{"L", "Cycle Layout (1×2 / 2×2 / 2×3 / Stage+Rail)"},
					{"B", "Bookmark Active Tile"},
					{"M", "Mute All Tiles"},
					{"Esc", "Exit Hero / Fullscreen"},
				},
			},
			{
				title: "Web Channels",
				items: []shortcutEntry{
					{"Ctrl+F", "Find in Page / Search View"},
					{"Ctrl++ / Ctrl+-", "Zoom In / Zoom Out"},
					{"Ctrl+0", "Reset Zoom (100%)"},
					{"Ctrl+W", state.Tr("shortcuts.hideToTray", "Hide to Tray / Close Window")},
					{"Ctrl+Q / Ctrl+Q ×2", state.Tr("shortcuts.doubleQuit", "Hide to Tray (Press Twice to Quit)")},
				},
			},
		}

		for _, g := range groups {
			pg := adw.NewPreferencesGroup()
			pg.SetTitle(g.title)
			for _, it := range g.items {
				row := adw.NewActionRow()
				row.SetTitle(it.desc)
				capLbl := gtk.NewLabel(it.keys)
				capLbl.AddCssClass("scena-keycap")
				capLbl.AddCssClass("numeric")
				capLbl.SetValign(gtk.AlignCenterValue)
				row.AddSuffix(&capLbl.Widget)
				pg.Add(&row.Widget)
			}
			body.Append(&pg.Widget)
		}

		clamp.SetChild(&body.Widget)
		scroll.SetChild(&clamp.Widget)
		tv.SetContent(&scroll.Widget)
		dlg.SetChild(&tv.Widget)
		mw.shortcutsDlg = dlg
	}
	mw.shortcutsDlg.Present(&mw.Win.Widget)
}
