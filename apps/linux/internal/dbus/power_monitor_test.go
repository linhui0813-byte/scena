package dbus

import (
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
)

func TestParseReducedMotionVariantAndPowerSignals(t *testing.T) {
	if r, ok := ParseReducedMotionVariant(dbus.MakeVariant(uint32(1))); !ok || !r {
		t.Fatalf("expected uint32(1) -> reduced=true, got r=%v ok=%v", r, ok)
	}
	if r, ok := ParseReducedMotionVariant(dbus.MakeVariant(dbus.MakeVariant(uint32(0)))); !ok || r {
		t.Fatalf("expected nested uint32(0) -> reduced=false, got r=%v ok=%v", r, ok)
	}
	if _, ok := ParseReducedMotionVariant("invalid"); ok {
		t.Fatal("expected string variant rejected")
	}

	reason, susp, ok := ParsePowerSignal(&dbus.Signal{
		Name: "org.freedesktop.login1.Manager.PrepareForSleep",
		Body: []any{true},
	})
	if !ok || reason != "sleep" || !susp {
		t.Fatalf("unexpected sleep signal parse: reason=%q susp=%v ok=%v", reason, susp, ok)
	}

	reason, susp, ok = ParsePowerSignal(&dbus.Signal{
		Name: "org.gnome.ScreenSaver.ActiveChanged",
		Body: []any{true},
	})
	if !ok || reason != "lock" || !susp {
		t.Fatalf("unexpected lock signal parse: reason=%q susp=%v ok=%v", reason, susp, ok)
	}

	reason, susp, ok = ParsePowerSignal(&dbus.Signal{
		Name: "org.freedesktop.portal.Settings.SettingChanged",
		Body: []any{"org.freedesktop.appearance", "reduced-motion", dbus.MakeVariant(uint32(1))},
	})
	if !ok || reason != "reduced-motion" || !susp {
		t.Fatalf("unexpected portal signal parse: reason=%q susp=%v ok=%v", reason, susp, ok)
	}

	if _, _, ok := ParsePowerSignal(&dbus.Signal{
		Name: "org.freedesktop.portal.Settings.SettingChanged",
		Body: []any{"org.freedesktop.appearance", "color-scheme", dbus.MakeVariant(uint32(1))},
	}); ok {
		t.Fatal("expected unrelated portal key ignored")
	}
}

func TestSNIMultiReasonSuspensionOrthogonal(t *testing.T) {
	s := &SNIService{
		animEnabled:  true,
		animInterval: 10 * time.Millisecond,
		done:         make(chan struct{}),
	}
	defer s.Close()

	s.SetPlaying(true)
	if !s.IsAnimating() {
		t.Fatal("expected animation running when playing and unsuspended")
	}

	s.SetSuspendedReason("sleep", true)
	if s.IsAnimating() || !s.IsSuspended() {
		t.Fatal("expected sleep to suspend tray animation")
	}

	s.SetSuspendedReason("lock", true)
	s.SetSuspendedReason("sleep", false)
	if s.IsAnimating() || !s.IsSuspended() {
		t.Fatal("expected clearing sleep while locked to remain suspended")
	}

	s.SetSuspendedReason("reduced-motion", true)
	s.SetSuspendedReason("lock", false)
	if s.IsAnimating() || !s.IsSuspended() {
		t.Fatal("expected clearing lock while reduced-motion active to remain suspended")
	}

	s.SetSuspendedReason("reduced-motion", false)
	if !s.IsAnimating() || s.IsSuspended() {
		t.Fatal("expected clearing final suspension reason to resume animation")
	}

	var nilPM *PowerMonitor
	nilPM.Close()
}
