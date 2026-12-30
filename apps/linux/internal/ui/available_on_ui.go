package ui

import (
	"fmt"
	"strings"

	"codeberg.org/puregotk/puregotk/v4/gio"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

func offerDisplayLabel(offer string) string {
	switch strings.ToLower(strings.TrimSpace(offer)) {
	case "local":
		return state.Tr("availability.offerLocal", "Local")
	case "free":
		return state.Tr("availability.offerFree", "Free")
	case "rent":
		return state.Tr("availability.offerRent", "Rent")
	case "buy":
		return state.Tr("availability.offerBuy", "Buy")
	default:
		return state.Tr("availability.offerSubscription", "Stream")
	}
}

// buildAvailableOnChips populates a GtkFlowBox with clickable brand-SVG provider chips
// routed through a single shared gio.SimpleActionGroup (zero Connect* in loops!).
func buildAvailableOnChips(flow *gtk.FlowBox, providers []state.AvailableOnProvider) {
	if flow == nil {
		return
	}
	clearFlowBoxChildren(flow)
	for i, p := range providers {
		btn := gtk.NewButton()
		btn.AddCssClass("scena-provider-chip")
		if p.OpensInScena {
			btn.AddCssClass("scena-provider-chip-scena")
		}
		box := gtk.NewBox(gtk.OrientationHorizontalValue, 6)
		iconName := "video-display-symbolic"
		if p.Offer == "local" {
			iconName = "folder-videos-symbolic"
		} else if p.SymbolSlug != "" && hasChannelSymbol(p.SymbolSlug) {
			iconName = "scena-ch-" + p.SymbolSlug + "-symbolic"
		}
		ic := gtk.NewImageFromIconName(iconName)
		ic.SetPixelSize(14)
		lbl := gtk.NewLabel(p.Name)
		lbl.AddCssClass("caption")
		offer := gtk.NewLabel(offerDisplayLabel(p.Offer))
		offer.AddCssClass("scena-provider-offer")
		box.Append(&ic.Widget)
		box.Append(&lbl.Widget)
		box.Append(&offer.Widget)
		if !p.OpensInScena && p.URL != "" {
			ext := gtk.NewImageFromIconName("external-link-symbolic")
			ext.SetPixelSize(11)
			box.Append(&ext.Widget)
		}
		btn.SetChild(&box.Widget)
		btn.SetActionName("avail.open")
		v := glib.NewVariantInt32(int32(i))
		btn.SetActionTargetValue(v)
		tip := p.Name + " · " + offerDisplayLabel(p.Offer)
		if p.OpensInScena && p.Offer != "local" {
			tip += " — " + state.Tr("availability.openInScena", "Open in Scena")
		}
		btn.SetTooltipText(tip)
		setA11yLabel(btn, tip)
		flow.Insert(&btn.Widget, -1)
	}
}

func makeRatingPillButton(iconName, cssClass string) (*gtk.Button, *gtk.Label) {
	btn := gtk.NewButton()
	btn.AddCssClass("flat")
	btn.AddCssClass(cssClass)
	box := gtk.NewBox(gtk.OrientationHorizontalValue, 4)
	ic := gtk.NewImageFromIconName(iconName)
	ic.SetPixelSize(14)
	lbl := gtk.NewLabel("")
	lbl.AddCssClass("numeric")
	lbl.AddCssClass("caption")
	box.Append(&ic.Widget)
	box.Append(&lbl.Widget)
	btn.SetChild(&box.Widget)
	btn.SetVisible(false)
	return btn, lbl
}

func formatVotesTooltip(label string, score *float64, votes *int, actionHint string) string {
	parts := []string{label}
	if score != nil {
		parts = append(parts, fmt.Sprintf("%.1f/10", *score))
	}
	if votes != nil && *votes > 0 {
		parts = append(parts, fmt.Sprintf(state.Tr("ratings.votesFormat", "(%s votes)"), formatCompactCount(*votes)))
	}
	if actionHint != "" {
		parts = append(parts, "— "+actionHint)
	}
	return strings.Join(parts, " ")
}

func formatCompactCount(n int) string {
	switch {
	case n >= 1_000_000:
		return fmt.Sprintf("%.1fM", float64(n)/1_000_000.0)
	case n >= 1_000:
		return fmt.Sprintf("%.1fK", float64(n)/1_000.0)
	default:
		return fmt.Sprintf("%d", n)
	}
}

func registerProviderActionGroup(target *gtk.Widget, providers func() []state.AvailableOnProvider, onOpen func(state.AvailableOnProvider)) (*gio.SimpleAction, func(gio.SimpleAction, uintptr)) {
	grp := gio.NewSimpleActionGroup()
	vt := glib.NewVariantType("i")
	act := gio.NewSimpleAction("open", vt)
	vt.Free()
	cb := func(_ gio.SimpleAction, paramPtr uintptr) {
		idx, ok := variantInt32FromPtr(paramPtr)
		if !ok {
			return
		}
		list := providers()
		if idx >= 0 && idx < len(list) && onOpen != nil {
			onOpen(list[idx])
		}
	}
	target.InsertActionGroup("avail", grp)
	grp.AddAction(act)
	return act, cb
}
