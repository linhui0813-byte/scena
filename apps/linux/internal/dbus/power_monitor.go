package dbus

import (
	"sync"

	"github.com/godbus/dbus/v5"
)

const (
	login1Interface        = "org.freedesktop.login1.Manager"
	login1PrepareForSleep  = "PrepareForSleep"
	gnomeScreenSaverIF     = "org.gnome.ScreenSaver"
	fdScreenSaverIF        = "org.freedesktop.ScreenSaver"
	screenSaverActiveChg   = "ActiveChanged"
	portalDesktopDest      = "org.freedesktop.portal.Desktop"
	portalDesktopPath      = dbus.ObjectPath("/org/freedesktop/portal/desktop")
	portalSettingsIF       = "org.freedesktop.portal.Settings"
	portalAppearanceNS     = "org.freedesktop.appearance"
	portalReducedMotionKey = "reduced-motion"
)

// PowerMonitor listens to system sleep, screen-lock, and desktop reduced-motion signals
// to suspend decorative SNI tray animation while preserving logical playback state.
type PowerMonitor struct {
	mu      sync.Mutex
	sysConn *dbus.Conn
	sesConn *dbus.Conn
	sysSig  chan *dbus.Signal
	sesSig  chan *dbus.Signal
	done    chan struct{}
	closed  bool
	onState func(reason string, suspended bool)
}

// ParseReducedMotionVariant interprets the XDG Desktop Portal reduced-motion value
// (0 = no preference, 1 = reduced motion). Handles nested dbus.Variant wrappers.
func ParseReducedMotionVariant(v any) (reduced bool, ok bool) {
	for i := 0; i < 4; i++ {
		dv, isVar := v.(dbus.Variant)
		if !isVar {
			break
		}
		v = dv.Value()
	}
	switch n := v.(type) {
	case uint32:
		return n == 1, true
	case int32:
		return n == 1, true
	case uint64:
		return n == 1, true
	case int64:
		return n == 1, true
	case bool:
		return n, true
	default:
		return false, false
	}
}

// ParsePowerSignal maps a D-Bus signal from login1, ScreenSaver, or Portal Settings
// into a (reason, suspended, matched) tuple.
func ParsePowerSignal(sig *dbus.Signal) (reason string, suspended bool, ok bool) {
	if sig == nil || len(sig.Body) == 0 {
		return "", false, false
	}
	switch sig.Name {
	case login1Interface + "." + login1PrepareForSleep:
		if sleeping, isBool := sig.Body[0].(bool); isBool {
			return "sleep", sleeping, true
		}
	case gnomeScreenSaverIF + "." + screenSaverActiveChg, fdScreenSaverIF + "." + screenSaverActiveChg:
		if locked, isBool := sig.Body[0].(bool); isBool {
			return "lock", locked, true
		}
	case portalSettingsIF + ".SettingChanged":
		if len(sig.Body) >= 3 {
			ns, okNS := sig.Body[0].(string)
			key, okKey := sig.Body[1].(string)
			if okNS && okKey && ns == portalAppearanceNS && key == portalReducedMotionKey {
				if reduced, valid := ParseReducedMotionVariant(sig.Body[2]); valid {
					return "reduced-motion", reduced, true
				}
			}
		}
	}
	return "", false, false
}

// StartPowerMonitor subscribes best-effort to login1 PrepareForSleep, GNOME/Freedesktop
// ScreenSaver ActiveChanged, and XDG Desktop Portal reduced-motion settings.
func StartPowerMonitor(onState func(reason string, suspended bool)) *PowerMonitor {
	pm := &PowerMonitor{
		done:    make(chan struct{}),
		onState: onState,
	}

	if sysConn, err := dbus.SystemBusPrivate(); err == nil {
		if sysConn.Auth(nil) == nil && sysConn.Hello() == nil {
			_ = sysConn.AddMatchSignal(
				dbus.WithMatchInterface(login1Interface),
				dbus.WithMatchMember(login1PrepareForSleep),
			)
			ch := make(chan *dbus.Signal, 8)
			sysConn.Signal(ch)
			pm.sysConn = sysConn
			pm.sysSig = ch
			go pm.watchLoop(ch)
		} else {
			_ = sysConn.Close()
		}
	}

	if sesConn, err := dbus.SessionBusPrivate(); err == nil {
		if sesConn.Auth(nil) == nil && sesConn.Hello() == nil {
			_ = sesConn.AddMatchSignal(
				dbus.WithMatchInterface(gnomeScreenSaverIF),
				dbus.WithMatchMember(screenSaverActiveChg),
			)
			_ = sesConn.AddMatchSignal(
				dbus.WithMatchInterface(fdScreenSaverIF),
				dbus.WithMatchMember(screenSaverActiveChg),
			)
			_ = sesConn.AddMatchSignal(
				dbus.WithMatchInterface(portalSettingsIF),
				dbus.WithMatchMember("SettingChanged"),
			)
			ch := make(chan *dbus.Signal, 16)
			sesConn.Signal(ch)
			pm.sesConn = sesConn
			pm.sesSig = ch
			go pm.watchLoop(ch)
			pm.queryInitialReducedMotion(sesConn)
		} else {
			_ = sesConn.Close()
		}
	}

	return pm
}

func (pm *PowerMonitor) queryInitialReducedMotion(conn *dbus.Conn) {
	if pm.onState == nil || conn == nil {
		return
	}
	obj := conn.Object(portalDesktopDest, portalDesktopPath)
	var val dbus.Variant
	if err := obj.Call(portalSettingsIF+".ReadOne", 0, portalAppearanceNS, portalReducedMotionKey).Store(&val); err == nil {
		if reduced, ok := ParseReducedMotionVariant(val); ok && reduced {
			pm.onState("reduced-motion", true)
		}
		return
	}
	var outer dbus.Variant
	if err := obj.Call(portalSettingsIF+".Read", 0, portalAppearanceNS, portalReducedMotionKey).Store(&outer); err == nil {
		if reduced, ok := ParseReducedMotionVariant(outer); ok && reduced {
			pm.onState("reduced-motion", true)
		}
	}
}

func (pm *PowerMonitor) watchLoop(ch <-chan *dbus.Signal) {
	for {
		select {
		case <-pm.done:
			return
		case sig := <-ch:
			if reason, suspended, ok := ParsePowerSignal(sig); ok {
				pm.mu.Lock()
				closed := pm.closed
				cb := pm.onState
				pm.mu.Unlock()
				if !closed && cb != nil {
					cb(reason, suspended)
				}
			}
		}
	}
}

// Close releases all D-Bus signal listeners and private connections.
func (pm *PowerMonitor) Close() {
	if pm == nil {
		return
	}
	pm.mu.Lock()
	if pm.closed {
		pm.mu.Unlock()
		return
	}
	pm.closed = true
	sysConn, sysSig := pm.sysConn, pm.sysSig
	sesConn, sesSig := pm.sesConn, pm.sesSig
	pm.sysConn, pm.sysSig = nil, nil
	pm.sesConn, pm.sesSig = nil, nil
	pm.mu.Unlock()

	close(pm.done)
	if sysConn != nil {
		sysConn.RemoveSignal(sysSig)
		_ = sysConn.Close()
	}
	if sesConn != nil {
		sesConn.RemoveSignal(sesSig)
		_ = sesConn.Close()
	}
}
