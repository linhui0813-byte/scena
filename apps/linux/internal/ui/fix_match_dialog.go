package ui

import (
	"context"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

var (
	reFixIMDbID   = regexp.MustCompile(`^tt\d{5,12}$`)
	reFixDoubanID = regexp.MustCompile(`^\d{5,12}$`)
)

type fixMatchDialog struct {
	dlg        *adw.Dialog
	view       *LocalMediaView
	target     models.LocalMediaItem
	searchEnt  *gtk.SearchEntry
	searchBtn  *gtk.Button
	statusLbl  *gtk.Label
	resultsBox *gtk.ListBox
	imdbEnt    *gtk.Entry
	doubanEnt  *gtk.Entry
	scoreEnt   *gtk.Entry
	results    []state.MatchSearchCandidate
	searchSeq  uint64

	onCancel   func(gtk.Button)
	onSave     func(gtk.Button)
	onClear    func(gtk.Button)
	onSearch   func(gtk.Button)
	onActivate func(gtk.SearchEntry)
	onRowPick  func(gtk.ListBox, uintptr)
}

func (v *LocalMediaView) PromptFixMatch(item models.LocalMediaItem) {
	if v.fixMatchDlg == nil {
		v.fixMatchDlg = newFixMatchDialog(v)
	}
	v.fixMatchDlg.open(item)
}

func newFixMatchDialog(v *LocalMediaView) *fixMatchDialog {
	d := &fixMatchDialog{view: v}
	dlg := adw.NewDialog()
	dlg.SetTitle(state.Tr("library.fixMatchTitle", "Fix Match"))
	dlg.SetContentWidth(560)
	dlg.SetContentHeight(600)
	d.dlg = dlg

	tv := adw.NewToolbarView()
	hb := adw.NewHeaderBar()
	hb.SetShowStartTitleButtons(false)
	hb.SetShowEndTitleButtons(false)

	cancelBtn := gtk.NewButtonWithLabel(state.Tr("panel.cancel", "Cancel"))
	d.onCancel = func(_ gtk.Button) { d.dlg.Close() }
	cancelBtn.ConnectClicked(&d.onCancel)
	hb.PackStart(&cancelBtn.Widget)

	saveBtn := gtk.NewButtonWithLabel(state.Tr("library.fixMatchPin", "Pin Match"))
	saveBtn.AddCssClass("suggested-action")
	d.onSave = func(_ gtk.Button) { d.savePin() }
	saveBtn.ConnectClicked(&d.onSave)
	hb.PackEnd(&saveBtn.Widget)

	clearBtn := gtk.NewButtonWithLabel(state.Tr("library.fixMatchClear", "Clear Match"))
	d.onClear = func(_ gtk.Button) { d.clearPin() }
	clearBtn.ConnectClicked(&d.onClear)
	hb.PackEnd(&clearBtn.Widget)
	tv.AddTopBar(&hb.Widget)

	scroll := gtk.NewScrolledWindow()
	scroll.SetPolicy(gtk.PolicyNeverValue, gtk.PolicyAutomaticValue)

	body := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	body.SetMarginTop(SpaceMD)
	body.SetMarginBottom(SpaceLG)
	body.SetMarginStart(SpaceLG)
	body.SetMarginEnd(SpaceLG)

	// Online search section (IMDb Suggestion API + TMDb when key configured).
	searchRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	searchEnt := gtk.NewSearchEntry()
	searchEnt.SetPlaceholderText(state.Tr("library.fixMatchSearchIMDbPlaceholder", "Search IMDb or TMDb title…"))
	searchEnt.SetHexpand(true)
	setA11yLabel(searchEnt, state.Tr("library.fixMatchSearchIMDbPlaceholder", "Search IMDb or TMDb title"))
	d.searchEnt = searchEnt
	d.onActivate = func(_ gtk.SearchEntry) { d.runSearch() }
	searchEnt.ConnectActivate(&d.onActivate)

	searchBtn := gtk.NewButtonWithLabel(state.Tr("library.fixMatchSearchButton", "Search"))
	searchBtn.AddCssClass("suggested-action")
	d.onSearch = func(_ gtk.Button) { d.runSearch() }
	searchBtn.ConnectClicked(&d.onSearch)
	d.searchBtn = searchBtn

	searchRow.Append(&searchEnt.Widget)
	searchRow.Append(&searchBtn.Widget)
	body.Append(&searchRow.Widget)

	statusLbl := gtk.NewLabel("")
	statusLbl.AddCssClass("caption")
	statusLbl.AddCssClass("dim-label")
	statusLbl.SetXalign(0)
	statusLbl.SetWrap(true)
	d.statusLbl = statusLbl
	body.Append(&statusLbl.Widget)

	resultsGrp := adw.NewPreferencesGroup()
	resultsGrp.SetTitle(state.Tr("library.fixMatchIMDbResults", "IMDb Results"))
	resultsBox := gtk.NewListBox()
	resultsBox.AddCssClass("boxed-list")
	resultsBox.SetSelectionMode(gtk.SelectionSingleValue)
	resultsBox.SetActivateOnSingleClick(true)
	d.resultsBox = resultsBox
	d.onRowPick = func(_ gtk.ListBox, rowPtr uintptr) {
		if rowPtr == 0 {
			return
		}
		row := gtk.ListBoxRowNewFromInternalPtr(rowPtr)
		if row == nil {
			return
		}
		idx := int(row.GetIndex())
		if idx < 0 || idx >= len(d.results) {
			return
		}
		d.pickCandidate(d.results[idx])
	}
	resultsBox.ConnectRowActivated(&d.onRowPick)
	resultsGrp.Add(&resultsBox.Widget)
	body.Append(&resultsGrp.Widget)

	// Manual metadata overrides section.
	manualGrp := adw.NewPreferencesGroup()
	manualGrp.SetTitle(state.Tr("library.fixMatchManualSection", "Manual Metadata"))

	manualBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	imdbEnt := gtk.NewEntry()
	imdbEnt.SetPlaceholderText(state.Tr("library.fixMatchIMDbID", "IMDb ID (e.g. tt1375666)"))
	dbEnt := gtk.NewEntry()
	dbEnt.SetPlaceholderText(state.Tr("library.fixMatchDoubanID", "Douban ID or URL"))
	scEnt := gtk.NewEntry()
	scEnt.SetPlaceholderText(state.Tr("library.fixMatchDoubanScore", "Douban Score (0–10)"))
	manualBox.Append(&imdbEnt.Widget)
	manualBox.Append(&dbEnt.Widget)
	manualBox.Append(&scEnt.Widget)
	manualGrp.Add(&manualBox.Widget)
	body.Append(&manualGrp.Widget)

	d.imdbEnt = imdbEnt
	d.doubanEnt = dbEnt
	d.scoreEnt = scEnt

	scroll.SetChild(&body.Widget)
	tv.SetContent(&scroll.Widget)
	dlg.SetChild(&tv.Widget)
	return d
}

func (d *fixMatchDialog) open(item models.LocalMediaItem) {
	d.target = item
	d.results = nil
	clearListBoxChildren(d.resultsBox)
	d.searchEnt.SetText(item.Title)
	d.imdbEnt.SetText(item.IMDbID)
	d.doubanEnt.SetText(item.DoubanID)
	if item.DoubanScore != nil {
		d.scoreEnt.SetText(fmt.Sprintf("%.1f", *item.DoubanScore))
	} else {
		d.scoreEnt.SetText("")
	}
	if d.view.app.Ratings != nil && d.view.app.Ratings.EffectiveTMDBKey() == "" {
		d.statusLbl.SetText(state.Tr("library.fixMatchNoKeyHint", "Configure an optional TMDb API key in Settings to search online, or enter metadata manually below."))
	} else {
		d.statusLbl.SetText("")
	}
	d.dlg.Present(&d.view.mw.Win.Widget)
	if strings.TrimSpace(item.Title) != "" && d.view.app.Ratings != nil {
		d.runSearch()
	}
}

func (d *fixMatchDialog) runSearch() {
	if d.view.app.Ratings == nil {
		return
	}
	query := strings.TrimSpace(d.searchEnt.GetText())
	if query == "" {
		return
	}
	d.searchSeq++
	seq := d.searchSeq
	kind := d.target.Kind
	d.statusLbl.SetText(state.Tr("library.fixMatchSearching", "Searching…"))
	d.searchBtn.SetSensitive(false)
	clearListBoxChildren(d.resultsBox)
	d.results = nil

	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
		defer cancel()
		imdbHits, tmdbHits, err := d.view.app.Ratings.SearchMatchCandidates(ctx, query, kind)
		d.view.app.dispatchUI(func() {
			if d.searchSeq != seq {
				return
			}
			d.searchBtn.SetSensitive(true)
			combined := make([]state.MatchSearchCandidate, 0, len(imdbHits)+len(tmdbHits))
			combined = append(combined, imdbHits...)
			combined = append(combined, tmdbHits...)
			d.results = combined
			if err != nil && len(combined) == 0 {
				d.statusLbl.SetText(err.Error())
				return
			}
			if len(combined) == 0 {
				d.statusLbl.SetText(state.Tr("library.fixMatchNoResults", "No matching titles found."))
				return
			}
			d.statusLbl.SetText(fmt.Sprintf(state.Tr("library.fixMatchResultCountFormat", "%d match(es) — select a row to populate IMDb ID."), len(combined)))
			for _, cand := range combined {
				row := adw.NewActionRow()
				title := cand.Title
				if cand.Year != nil {
					title = fmt.Sprintf("%s (%d)", cand.Title, *cand.Year)
				}
				row.SetTitle(escMarkup(title))
				var subParts []string
				if cand.IMDbID != "" {
					subParts = append(subParts, cand.IMDbID)
				} else if cand.TMDBID != nil {
					subParts = append(subParts, fmt.Sprintf("tmdb:%d", *cand.TMDBID))
				}
				if cand.Kind != "" {
					subParts = append(subParts, strings.ToUpper(cand.Kind))
				}
				if cand.Overview != "" {
					ov := cand.Overview
					if len(ov) > 80 {
						ov = ov[:80] + "…"
					}
					subParts = append(subParts, ov)
				}
				row.SetSubtitle(escMarkup(strings.Join(subParts, " · ")))

				srcBadge := gtk.NewLabel(strings.ToUpper(cand.Source))
				srcBadge.AddCssClass("scena-badge-builtin")
				srcBadge.SetValign(gtk.AlignCenterValue)
				row.AddSuffix(&srcBadge.Widget)
				row.SetActivatable(true)
				d.resultsBox.Append(&row.Widget)
			}
		})
	}()
}

func (d *fixMatchDialog) pickCandidate(cand state.MatchSearchCandidate) {
	if cand.IMDbID != "" {
		d.imdbEnt.SetText(cand.IMDbID)
		d.statusLbl.SetText(fmt.Sprintf(state.Tr("library.fixMatchSelectedFormat", "Selected %s (%s)"), cand.Title, cand.IMDbID))
		return
	}
	if cand.TMDBID != nil && d.view.app.Ratings != nil {
		tid := *cand.TMDBID
		kind := cand.Kind
		d.statusLbl.SetText(state.Tr("library.fixMatchSearching", "Resolving IMDb ID…"))
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
			defer cancel()
			imdbID, err := d.view.app.Ratings.ResolveTMDBIMDbID(ctx, tid, kind)
			d.view.app.dispatchUI(func() {
				if err != nil || imdbID == "" {
					d.statusLbl.SetText(state.Tr("library.fixMatchNoResults", "No IMDb ID linked to this TMDb entry."))
					return
				}
				d.imdbEnt.SetText(imdbID)
				d.statusLbl.SetText(fmt.Sprintf(state.Tr("library.fixMatchSelectedFormat", "Selected %s (%s)"), cand.Title, imdbID))
			})
		}()
	}
}

func (d *fixMatchDialog) savePin() {
	if d.view.app.Kernel == nil || d.view.app.RatingsCacheHandle == "" {
		d.dlg.Close()
		return
	}
	imdb := strings.ToLower(strings.TrimSpace(d.imdbEnt.GetText()))
	if imdb != "" && !reFixIMDbID.MatchString(imdb) {
		d.statusLbl.SetText(state.Tr("library.fixMatchInvalidIMDbID", "IMDb ID must start with tt followed by digits (e.g., tt1375666)."))
		return
	}
	db := strings.TrimSpace(d.doubanEnt.GetText())
	if db != "" && !reFixDoubanID.MatchString(db) {
		d.statusLbl.SetText(state.Tr("library.fixMatchInvalidDoubanID", "Douban ID must contain digits only."))
		return
	}
	var scorePtr *float64
	if scRaw := strings.TrimSpace(d.scoreEnt.GetText()); scRaw != "" {
		f, err := strconv.ParseFloat(scRaw, 64)
		if err != nil || f < 0 || f > 10 {
			d.statusLbl.SetText(state.Tr("library.fixMatchInvalidScore", "Enter a valid score between 0 and 10."))
			return
		}
		scorePtr = &f
	}
	pin := coreabi.RatingsPin{
		SubjectKey:    "local:" + d.target.Path,
		LockedAtEpoch: time.Now().Unix(),
	}
	if imdb != "" {
		pin.IMDbID = &imdb
	}
	if db != "" {
		pin.DoubanID = &db
	}
	if scorePtr != nil {
		pin.DoubanScore = scorePtr
	}
	if err := d.view.app.Kernel.PutRatingsPin(d.view.app.RatingsCacheHandle, pin); err != nil {
		d.view.mw.ShowToast(err.Error())
		return
	}
	d.view.mw.ShowToast(state.Tr("library.fixMatchAppliedMatch", "Match saved."))
	d.dlg.Close()
	d.view.Refresh()
}

func (d *fixMatchDialog) clearPin() {
	if d.view.app.Kernel != nil && d.view.app.RatingsCacheHandle != "" {
		_ = d.view.app.Kernel.DeleteRatingsPin(d.view.app.RatingsCacheHandle, "local:"+d.target.Path)
	}
	d.imdbEnt.SetText("")
	d.doubanEnt.SetText("")
	d.scoreEnt.SetText("")
	d.dlg.Close()
	d.view.Refresh()
}
