package ui

import (
	"context"
	"strings"
	"sync"
	"time"
	"unsafe"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gio"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gobject"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

// hasAdw checks runtime Libadwaita version so 1.6+ constructors never hit nil PuregoSafeRegister traps on 1.5 hosts.
func hasAdw(minor uint) bool {
	major := adw.GetMajorVersion()
	return major > 1 || (major == 1 && adw.GetMinorVersion() >= uint32(minor))
}

func wrapAsyncResult(ptr uintptr) *gio.AsyncResultBase {
	return &gio.AsyncResultBase{Ptr: ptr}
}

// notifySlot holds a GC-reachable callback variable on an owning struct so purego never sees a local stack pointer.
type notifySlot struct {
	cb func(gobject.Object, uintptr)
}

func (s *notifySlot) watchBool(obj *gobject.Object, get func() bool, onChange func(bool)) {
	last := get()
	s.cb = func(_ gobject.Object, _ uintptr) {
		cur := get()
		if cur != last {
			last = cur
			onChange(cur)
		}
	}
	obj.ConnectNotify(&s.cb)
}

func (s *notifySlot) watchUint(obj *gobject.Object, get func() uint32, onChange func(uint32)) {
	last := get()
	s.cb = func(_ gobject.Object, _ uintptr) {
		cur := get()
		if cur != last {
			last = cur
			onChange(cur)
		}
	}
	obj.ConnectNotify(&s.cb)
}

func (s *notifySlot) watchString(obj *gobject.Object, get func() string, onChange func(string)) {
	last := get()
	s.cb = func(_ gobject.Object, _ uintptr) {
		cur := get()
		if cur != last {
			last = cur
			onChange(cur)
		}
	}
	obj.ConnectNotify(&s.cb)
}

func variantInt32FromPtr(paramPtr uintptr) (int, bool) {
	if paramPtr == 0 {
		return 0, false
	}
	v := (*glib.Variant)(unsafe.Pointer(paramPtr)) // nolint:unsafeptr // GIO-owned GVariant* passed for signal callback duration.
	return int(v.GetInt32()), true
}

// asyncCallbackRegistry multiplexes ALL gio.AsyncReadyCallback invocations across the entire app
// through a single permanent purego callback slot (prevents maxCB = 2000 exhaustion and GC-unsafe local &cb).
var (
	asyncMu       sync.Mutex
	asyncNextID   uintptr = 1
	asyncHandlers         = map[uintptr]func(uintptr){}
	asyncSharedCB gio.AsyncReadyCallback
)

func init() {
	asyncSharedCB = func(_ uintptr, resPtr uintptr, userData uintptr) {
		asyncMu.Lock()
		fn := asyncHandlers[userData]
		delete(asyncHandlers, userData)
		asyncMu.Unlock()
		if fn != nil {
			fn(resPtr)
		}
	}
}

// registerAsyncCallback returns the single shared AsyncReadyCallback pointer plus a unique userData token.
func registerAsyncCallback(fn func(resPtr uintptr)) (*gio.AsyncReadyCallback, uintptr) {
	asyncMu.Lock()
	id := asyncNextID
	asyncNextID++
	asyncHandlers[id] = fn
	asyncMu.Unlock()
	return &asyncSharedCB, id
}

// SyncSNIPlayback aggregates active playback across Cinema and Video Wall so an inactive stage
// or failed tile load never clobbers another stage's playing tray animation.
func (a *AppController) SyncSNIPlayback() {
	if a == nil || a.SNI == nil {
		return
	}
	playing := false
	if a.Window != nil {
		if a.Window.Cinema != nil && a.Window.Cinema.isPlaying {
			playing = true
		} else if a.Window.VideoWall != nil && a.Window.VideoWall.IsActivelyPlaying() {
			playing = true
		}
	}
	a.SNI.SetPlaying(playing)
}

func (a *AppController) handleQuitShortcut() {
	if a.QuitProtection == nil {
		a.QuitProtection = NewQuitProtectionPolicy(QuitProtectionWindow, nil)
	}
	if a.QuitProtection.HandleKeyboardQuit() == QuitActionQuitNow {
		a.cancelQuitArm()
		a.AdwApp.Quit()
		return
	}
	// Keep the window visible & focused during the 1.5s arm window so a second Ctrl+Q
	// reaches Scena instead of the app underneath; hide to tray only when the timer expires.
	if a.Window != nil {
		a.Window.ShowToast(state.Tr("quitProtection.toastHint", "Press Ctrl+Q again to quit"))
	}
	a.scheduleQuitArmExpiry()
}

func (a *AppController) cancelQuitArm() {
	a.quitArmGen++
	if a.quitArmTimerID != 0 {
		glib.SourceRemove(a.quitArmTimerID)
		a.quitArmTimerID = 0
	}
	if a.QuitProtection != nil {
		a.QuitProtection.Reset()
	}
}

func (a *AppController) scheduleQuitArmExpiry() {
	if a.quitArmTimerID != 0 {
		glib.SourceRemove(a.quitArmTimerID)
		a.quitArmTimerID = 0
	}
	a.quitArmGen++
	gen := a.quitArmGen
	a.onQuitArmTimer = func(_ uintptr) bool {
		a.quitArmTimerID = 0
		if gen != a.quitArmGen {
			return false
		}
		if a.QuitProtection != nil {
			a.QuitProtection.Reset()
		}
		if a.Window != nil && a.SNI != nil && a.SNI.IsRegistered() {
			a.Window.HideToTray()
		}
		return false
	}
	a.quitArmTimerID = glib.TimeoutAdd(uint32(QuitProtectionWindow/time.Millisecond), &a.onQuitArmTimer, 0)
}

func shouldShowUpdateToastInPrefs(preferPrefs, prefsOpen bool) bool {
	return preferPrefs && prefsOpen
}

func (mw *MainWindow) showUpdateToast(t *adw.Toast, preferPrefs bool) {
	if shouldShowUpdateToastInPrefs(preferPrefs, mw.prefsDlg.IsOpen()) {
		mw.prefsDlg.Dialog.AddToast(t)
		return
	}
	mw.ToastOverlay.AddToast(t)
}

// CheckForUpdates checks GitHub Releases asynchronously and shows a localized toast with an optional release link.
func (mw *MainWindow) CheckForUpdates() {
	mw.checkForUpdates(false)
}

func (mw *MainWindow) checkForUpdates(preferPrefs bool) {
	if mw == nil || mw.App == nil || mw.App.updateCheckBusy {
		return
	}
	mw.App.updateCheckBusy = true
	checking := adw.NewToast(state.Tr("updates.checking", "Checking for updates…"))
	checking.SetTimeout(4)
	mw.showUpdateToast(checking, preferPrefs)
	go func() {
		info, hasUpdate, err := CheckLatestRelease(context.Background(), AppVersion, LatestReleaseAPIURL)
		mw.App.dispatchUI(func() {
			mw.App.updateCheckBusy = false
			if err != nil {
				t := adw.NewToast(state.Tr("updates.checkFailed", "Could not check for updates"))
				t.SetTimeout(4)
				mw.showUpdateToast(t, preferPrefs)
				return
			}
			if !hasUpdate {
				mw.App.latestReleaseURL = ""
				t := adw.NewToast(state.Tr("updates.upToDate", "Scena is up to date"))
				t.SetTimeout(4)
				mw.showUpdateToast(t, preferPrefs)
				return
			}
			mw.App.latestReleaseURL = info.HTMLURL
			tmpl := state.Tr("updates.availableFormat", "Update Available: %@…")
			msg := strings.Replace(tmpl, "%@", info.TagName, 1)
			t := adw.NewToast(msg)
			t.SetTimeout(8)
			t.SetButtonLabel(state.Tr("updates.openReleasePage", "View Release"))
			t.SetActionName("app.open-update-release")
			mw.showUpdateToast(t, preferPrefs)
		})
	}()
}

// OpenLatestReleaseURL launches the previously validated GitHub release page via GtkUriLauncher.
func (mw *MainWindow) OpenLatestReleaseURL() {
	if mw == nil || mw.App == nil {
		return
	}
	target := mw.App.latestReleaseURL
	if !IsSafeReleaseURL(target) {
		return
	}
	launcher := gtk.NewUriLauncher(target)
	cb, token := registerAsyncCallback(func(resPtr uintptr) {
		_, _ = launcher.LaunchFinish(wrapAsyncResult(resPtr))
	})
	launcher.Launch(&mw.Win.Window, nil, cb, token)
}
