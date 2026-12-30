package ui

import (
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/models"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

const maxNavHistoryEntries = 50

// navHistoryStack maintains bounded browser-style back/forward navigation routes for MainWindow.
type navHistoryStack struct {
	backStack    []models.Route
	forwardStack []models.Route
	current      models.Route
	hasCurrent   bool
	maxEntries   int
}

func newNavHistoryStack(initial models.Route) *navHistoryStack {
	return &navHistoryStack{
		current:    initial,
		hasCurrent: initial.Kind != "",
		maxEntries: maxNavHistoryEntries,
	}
}

func sameRoute(a, b models.Route) bool {
	return a.Kind == b.Kind && a.ChannelID == b.ChannelID && a.RawURL == b.RawURL
}

// Push records a fresh user navigation, ignoring consecutive duplicates and clearing forward history.
func (h *navHistoryStack) Push(next models.Route) {
	if h == nil || next.Kind == "" || next.Kind == "settings" {
		return
	}
	if h.hasCurrent && sameRoute(h.current, next) {
		return
	}
	if h.hasCurrent {
		h.backStack = append(h.backStack, h.current)
		limit := h.maxEntries
		if limit <= 0 {
			limit = maxNavHistoryEntries
		}
		if len(h.backStack) > limit {
			h.backStack = append([]models.Route(nil), h.backStack[len(h.backStack)-limit:]...)
		}
	}
	h.current = next
	h.hasCurrent = true
	h.forwardStack = nil
}

// Back pops the previous route from backStack and pushes current onto forwardStack.
func (h *navHistoryStack) Back() (models.Route, bool) {
	if h == nil || len(h.backStack) == 0 {
		return models.Route{}, false
	}
	prev := h.backStack[len(h.backStack)-1]
	h.backStack = h.backStack[:len(h.backStack)-1]
	if h.hasCurrent {
		h.forwardStack = append(h.forwardStack, h.current)
	}
	h.current = prev
	h.hasCurrent = true
	return prev, true
}

// Forward pops the next route from forwardStack and pushes current onto backStack.
func (h *navHistoryStack) Forward() (models.Route, bool) {
	if h == nil || len(h.forwardStack) == 0 {
		return models.Route{}, false
	}
	next := h.forwardStack[len(h.forwardStack)-1]
	h.forwardStack = h.forwardStack[:len(h.forwardStack)-1]
	if h.hasCurrent {
		h.backStack = append(h.backStack, h.current)
	}
	h.current = next
	h.hasCurrent = true
	return next, true
}

func (h *navHistoryStack) CanGoBack() bool    { return h != nil && len(h.backStack) > 0 }
func (h *navHistoryStack) CanGoForward() bool { return h != nil && len(h.forwardStack) > 0 }

func (mw *MainWindow) buildNavHistoryButtons() (*gtk.Button, *gtk.Button) {
	backBtn := gtk.NewButtonFromIconName("go-previous-symbolic")
	backBtn.SetTooltipText(state.Tr("a11y.goBack", "Go back") + " (Alt+←)")
	setA11yLabel(backBtn, state.Tr("a11y.goBack", "Go back"))
	backBtn.SetSensitive(false)
	mw.onNavBack = func(_ gtk.Button) { mw.NavigateBack() }
	backBtn.ConnectClicked(&mw.onNavBack)

	fwdBtn := gtk.NewButtonFromIconName("go-next-symbolic")
	fwdBtn.SetTooltipText(state.Tr("a11y.goForward", "Go forward") + " (Alt+→)")
	setA11yLabel(fwdBtn, state.Tr("a11y.goForward", "Go forward"))
	fwdBtn.SetSensitive(false)
	mw.onNavForward = func(_ gtk.Button) { mw.NavigateForward() }
	fwdBtn.ConnectClicked(&mw.onNavForward)
	return backBtn, fwdBtn
}

func (mw *MainWindow) syncNavButtons() {
	if mw.navBackBtn != nil {
		mw.navBackBtn.SetSensitive(mw.navHistory.CanGoBack())
	}
	if mw.navFwdBtn != nil {
		mw.navFwdBtn.SetSensitive(mw.navHistory.CanGoForward())
	}
}

func (mw *MainWindow) NavigateBack() bool {
	prev, ok := mw.navHistory.Back()
	if !ok {
		return false
	}
	mw.inHistoryJump = true
	mw.Navigate(prev)
	mw.inHistoryJump = false
	mw.syncNavButtons()
	return true
}

func (mw *MainWindow) NavigateForward() bool {
	next, ok := mw.navHistory.Forward()
	if !ok {
		return false
	}
	mw.inHistoryJump = true
	mw.Navigate(next)
	mw.inHistoryJump = false
	mw.syncNavButtons()
	return true
}
