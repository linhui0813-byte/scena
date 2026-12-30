package ui

import (
	"fmt"
	"strconv"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"codeberg.org/puregotk/puregotk/v4/pango"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

type libraryDetailDialog struct {
	dlg          *adw.Dialog
	view         *LocalMediaView
	target       models.LocalMediaItem
	heroBackdrop *gtk.Picture
	posterPic    *gtk.Picture
	posterIcon   *gtk.Image
	titleLbl     *gtk.Label
	metaLbl      *gtk.Label
	imdbBadge    *gtk.Label
	doubanBadge  *gtk.Label
	ratingRow    *gtk.Box
	watchBtn     *gtk.Button
	plotLbl      *gtk.Label
	genreBox     *gtk.Box
	genreFlow    *gtk.FlowBox
	castBox      *gtk.Box
	castFlow     *gtk.FlowBox
	localRow     *adw.ActionRow

	onPlay       func(gtk.Button)
	onFromStart  func(gtk.Button)
	onFixMatch   func(gtk.Button)
	onMarkToggle func(gtk.Button)
	onOpenLocal  func(gtk.Button)
}

func (v *LocalMediaView) ShowDetails(item models.LocalMediaItem) {
	if v.detail == nil {
		v.detail = newLibraryDetailDialog(v)
	}
	v.detail.populate(item)
	v.detail.dlg.Present(&v.mw.Win.Widget)
}

func newLibraryDetailDialog(v *LocalMediaView) *libraryDetailDialog {
	d := &libraryDetailDialog{view: v}
	dlg := adw.NewDialog()
	dlg.SetTitle(state.Tr("library.details", "Details"))
	dlg.SetContentWidth(760)
	dlg.SetContentHeight(560)
	d.dlg = dlg

	d.onPlay = func(_ gtk.Button) {
		t := d.target
		d.dlg.Close()
		d.view.playItem(t, -1)
	}
	d.onFromStart = func(_ gtk.Button) {
		t := d.target
		d.dlg.Close()
		d.view.playItem(t, 0)
	}
	d.onFixMatch = func(_ gtk.Button) {
		t := d.target
		d.dlg.Close()
		d.view.PromptFixMatch(t)
	}
	d.onMarkToggle = func(_ gtk.Button) {
		cur := d.view.app.Prefs.IsLocalWatched(d.target.Path)
		_ = d.view.app.Prefs.SetLocalWatched(d.target.Path, !cur)
		d.view.applyFilter()
		d.populate(d.target)
	}
	d.onOpenLocal = func(_ gtk.Button) {
		t := d.target
		d.dlg.Close()
		d.view.playItem(t, -1)
	}

	tv := adw.NewToolbarView()
	hb := adw.NewHeaderBar()
	tv.AddTopBar(&hb.Widget)

	scroll := gtk.NewScrolledWindow()
	scroll.SetPolicy(gtk.PolicyNeverValue, gtk.PolicyAutomaticValue)
	body := gtk.NewBox(gtk.OrientationVerticalValue, 0)

	// Theatrical dark hero header built once (zero callback churn across re-opens).
	hero := gtk.NewOverlay()
	hero.AddCssClass("scena-detail-hero")
	hero.SetSizeRequest(-1, 270)
	hero.SetOverflow(gtk.OverflowHiddenValue)

	heroBg := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	heroBg.AddCssClass("scena-poster-slot")
	heroBg.SetHexpand(true)
	heroBg.SetVexpand(true)
	hero.SetChild(&heroBg.Widget)

	bp := gtk.NewPicture()
	bp.SetCanShrink(true)
	bp.SetHexpand(true)
	bp.SetVexpand(true)
	bp.SetContentFit(gtk.ContentFitCoverValue)
	bp.SetVisible(false)
	d.heroBackdrop = bp
	hero.AddOverlay(&bp.Widget)

	scrim := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	scrim.AddCssClass("scena-detail-scrim")
	scrim.SetHexpand(true)
	scrim.SetVexpand(true)
	hero.AddOverlay(&scrim.Widget)

	heroContent := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceLG)
	heroContent.SetMarginTop(SpaceLG)
	heroContent.SetMarginBottom(SpaceLG)
	heroContent.SetMarginStart(SpaceLG)
	heroContent.SetMarginEnd(SpaceLG)
	heroContent.SetValign(gtk.AlignEndValue)

	posterOverlay := gtk.NewOverlay()
	posterOverlay.AddCssClass("scena-art-frame")
	posterOverlay.SetOverflow(gtk.OverflowHiddenValue)
	posterFrame := gtk.NewAspectFrame(0.5, 0.5, 2.0/3.0, false)
	posterFrame.SetSizeRequest(132, 198)
	posterFrame.SetObeyChild(false)

	posterBg := gtk.NewBox(gtk.OrientationVerticalValue, 0)
	posterBg.AddCssClass("scena-poster-slot-alt")
	posterBg.SetHexpand(true)
	posterBg.SetVexpand(true)
	posterOverlay.SetChild(&posterBg.Widget)

	pp := gtk.NewPicture()
	pp.SetCanShrink(true)
	pp.SetHexpand(true)
	pp.SetVexpand(true)
	pp.SetContentFit(gtk.ContentFitCoverValue)
	pp.SetVisible(false)
	d.posterPic = pp
	posterOverlay.AddOverlay(&pp.Widget)

	pi := gtk.NewImageFromIconName("video-x-generic-symbolic")
	pi.AddCssClass("scena-plate-icon")
	pi.SetPixelSize(44)
	pi.SetHalign(gtk.AlignCenterValue)
	pi.SetValign(gtk.AlignCenterValue)
	d.posterIcon = pi
	posterOverlay.AddOverlay(&pi.Widget)

	posterFrame.SetChild(&posterOverlay.Widget)
	heroContent.Append(&posterFrame.Widget)

	metaCol := gtk.NewBox(gtk.OrientationVerticalValue, SpaceSM)
	metaCol.SetValign(gtk.AlignEndValue)
	metaCol.SetHexpand(true)

	title := gtk.NewLabel("")
	title.AddCssClass("title-1")
	title.AddCssClass("scena-cinema-title")
	title.SetXalign(0)
	title.SetWrap(true)
	title.SetEllipsize(pango.EllipsizeEndValue)
	title.SetLines(2)
	d.titleLbl = title
	metaCol.Append(&title.Widget)

	meta := gtk.NewLabel("")
	meta.AddCssClass("scena-cinema-dim")
	meta.SetXalign(0)
	d.metaLbl = meta
	metaCol.Append(&meta.Widget)

	ratingRow := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	imdbBadge := gtk.NewLabel("")
	imdbBadge.AddCssClass("scena-rating-badge")
	imdbBadge.AddCssClass("numeric")
	doubanBadge := gtk.NewLabel("")
	doubanBadge.AddCssClass("scena-douban-badge")
	doubanBadge.AddCssClass("numeric")
	ratingRow.Append(&imdbBadge.Widget)
	ratingRow.Append(&doubanBadge.Widget)
	d.ratingRow = ratingRow
	d.imdbBadge = imdbBadge
	d.doubanBadge = doubanBadge
	metaCol.Append(&ratingRow.Widget)

	actions := gtk.NewBox(gtk.OrientationHorizontalValue, SpaceXS)
	playBtn := gtk.NewButtonWithLabel(state.Tr("action.play", "Play"))
	playBtn.AddCssClass("pill")
	playBtn.AddCssClass("suggested-action")
	playBtn.ConnectClicked(&d.onPlay)
	actions.Append(&playBtn.Widget)

	startBtn := gtk.NewButtonWithLabel(state.Tr("library.playFromStart", "Play from Start"))
	startBtn.AddCssClass("pill")
	startBtn.ConnectClicked(&d.onFromStart)
	actions.Append(&startBtn.Widget)

	watchBtn := gtk.NewButtonWithLabel(state.Tr("library.markWatchedShort", "Mark Watched"))
	watchBtn.AddCssClass("pill")
	watchBtn.ConnectClicked(&d.onMarkToggle)
	d.watchBtn = watchBtn
	actions.Append(&watchBtn.Widget)

	fixBtn := gtk.NewButtonWithLabel(state.Tr("library.fixMatch", "Fix Match…"))
	fixBtn.AddCssClass("pill")
	fixBtn.ConnectClicked(&d.onFixMatch)
	actions.Append(&fixBtn.Widget)
	metaCol.Append(&actions.Widget)

	heroContent.Append(&metaCol.Widget)
	hero.AddOverlay(&heroContent.Widget)
	body.Append(&hero.Widget)

	details := gtk.NewBox(gtk.OrientationVerticalValue, SpaceMD)
	details.SetMarginTop(SpaceLG)
	details.SetMarginBottom(SpaceLG)
	details.SetMarginStart(SpaceLG)
	details.SetMarginEnd(SpaceLG)

	plotHdr := gtk.NewLabel(state.Tr("library.details", "Details"))
	plotHdr.AddCssClass("title-4")
	plotHdr.SetXalign(0)
	details.Append(&plotHdr.Widget)

	plotLbl := gtk.NewLabel("")
	plotLbl.SetXalign(0)
	plotLbl.SetWrap(true)
	d.plotLbl = plotLbl
	details.Append(&plotLbl.Widget)

	genreBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceXS)
	genreFlow := gtk.NewFlowBox()
	genreFlow.SetSelectionMode(gtk.SelectionNoneValue)
	genreFlow.SetColumnSpacing(SpaceXS)
	genreFlow.SetRowSpacing(SpaceXS)
	genreBox.Append(&genreFlow.Widget)
	d.genreBox = genreBox
	d.genreFlow = genreFlow
	details.Append(&genreBox.Widget)

	castBox := gtk.NewBox(gtk.OrientationVerticalValue, SpaceXS)
	castHdr := gtk.NewLabel(state.Tr("library.cast", "Cast"))
	castHdr.AddCssClass("title-4")
	castHdr.SetXalign(0)
	castFlow := gtk.NewFlowBox()
	castFlow.SetSelectionMode(gtk.SelectionNoneValue)
	castFlow.SetColumnSpacing(SpaceXS)
	castFlow.SetRowSpacing(SpaceXS)
	castBox.Append(&castHdr.Widget)
	castBox.Append(&castFlow.Widget)
	d.castBox = castBox
	d.castFlow = castFlow
	details.Append(&castBox.Widget)

	availGrp := adw.NewPreferencesGroup()
	availGrp.SetTitle(state.Tr("availability.sectionTitle", "Available On"))
	availGrp.SetDescription(state.Tr("availability.emptyNoTMDbKey", "Add a free TMDb API key in Settings to check streaming availability."))
	localRow := adw.NewActionRow()
	localRow.SetTitle(state.Tr("availability.localMedia", "Local Media"))
	ic := gtk.NewImageFromIconName("folder-videos-symbolic")
	localRow.AddPrefix(&ic.Widget)
	lpBtn := gtk.NewButtonWithLabel(state.Tr("availability.offerLocal", "Play"))
	lpBtn.AddCssClass("suggested-action")
	lpBtn.SetValign(gtk.AlignCenterValue)
	lpBtn.ConnectClicked(&d.onOpenLocal)
	localRow.AddSuffix(&lpBtn.Widget)
	d.localRow = localRow
	availGrp.Add(&localRow.Widget)
	details.Append(&availGrp.Widget)

	body.Append(&details.Widget)
	scroll.SetChild(&body.Widget)
	tv.SetContent(&scroll.Widget)
	dlg.SetChild(&tv.Widget)
	return d
}

func (d *libraryDetailDialog) populate(item models.LocalMediaItem) {
	d.target = item
	d.dlg.SetTitle(item.Title)
	d.titleLbl.SetText(item.Title)

	metaParts := []string{strings.ToUpper(item.Kind)}
	if item.Year != nil {
		metaParts = append(metaParts, strconv.Itoa(*item.Year))
	}
	if item.RuntimeMinutes != nil && *item.RuntimeMinutes > 0 {
		metaParts = append(metaParts, fmt.Sprintf("%dm", *item.RuntimeMinutes))
	}
	if len(item.SourceTags) > 0 {
		metaParts = append(metaParts, strings.Join(item.SourceTags, " · "))
	}
	d.metaLbl.SetText(strings.Join(metaParts, " · "))

	var empty *gdk.MemoryTexture
	d.heroBackdrop.SetPaintable(empty)
	d.heroBackdrop.SetVisible(false)
	d.posterPic.SetPaintable(empty)
	d.posterPic.SetVisible(false)
	d.posterIcon.SetVisible(true)
	if item.PosterPath != "" {
		if blurTex := makeBlurBackdropTexture(item.PosterPath, 128, 64); blurTex != nil {
			d.heroBackdrop.SetPaintable(blurTex)
			blurTex.Unref()
			d.heroBackdrop.SetVisible(true)
		}
		if tex, err := gdk.NewTextureFromFilename(item.PosterPath); err == nil && tex != nil {
			d.posterPic.SetPaintable(tex)
			tex.Unref()
			d.posterPic.SetVisible(true)
			d.posterIcon.SetVisible(false)
		}
	}

	hasIMDb := item.IMDbRating != nil
	hasDouban := item.DoubanScore != nil
	d.imdbBadge.SetVisible(hasIMDb)
	if hasIMDb {
		d.imdbBadge.SetText(fmt.Sprintf("%s %.1f", state.Tr("ratings.imdbShort", "IMDb"), *item.IMDbRating))
	}
	d.doubanBadge.SetVisible(hasDouban)
	if hasDouban {
		d.doubanBadge.SetText(fmt.Sprintf("%s %.1f", state.Tr("ratings.doubanShort", "Douban"), *item.DoubanScore))
	}
	d.ratingRow.SetVisible(hasIMDb || hasDouban)

	if d.view.app.Prefs.IsLocalWatched(item.Path) {
		d.watchBtn.SetLabel(state.Tr("library.markUnwatchedShort", "Mark Unwatched"))
	} else {
		d.watchBtn.SetLabel(state.Tr("library.markWatchedShort", "Mark Watched"))
	}

	plotText := strings.TrimSpace(item.Plot)
	if plotText == "" {
		d.plotLbl.SetText(state.Tr("ratings.empty", "No ratings found"))
		d.plotLbl.AddCssClass("dim-label")
	} else {
		d.plotLbl.SetText(plotText)
		d.plotLbl.RemoveCssClass("dim-label")
	}

	clearFlowBoxChildren(d.genreFlow)
	d.genreBox.SetVisible(len(item.Genres) > 0)
	for _, g := range item.Genres {
		gl := gtk.NewLabel(g)
		gl.AddCssClass("scena-genre-pill")
		d.genreFlow.Insert(&gl.Widget, -1)
	}

	clearFlowBoxChildren(d.castFlow)
	d.castBox.SetVisible(len(item.Cast) > 0)
	for _, c := range item.Cast {
		cl := gtk.NewLabel(c)
		cl.AddCssClass("scena-genre-pill")
		d.castFlow.Insert(&cl.Widget, -1)
	}

	d.localRow.SetSubtitle(item.Path)
}
