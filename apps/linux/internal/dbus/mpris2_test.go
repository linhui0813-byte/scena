package dbus

import "testing"

func TestMPRISAndSNISafeWhenNilOrClosed(t *testing.T) {
	var nilM *MPRISService
	nilM.UpdateState("Playing", "Title", "Sub", 1, 2, 0.5)
	nilM.Close()

	var nilS *SNIService
	nilS.SetStatusText("Playing")
	nilS.Close()

	m := &MPRISService{closed: true}
	m.UpdateState("Playing", "Title", "Sub", 1, 2, 0.5)
	m.Close()

	s := &SNIService{closed: true}
	s.SetStatusText("Playing")
	s.Close()
}

func TestMPRISUpdateStateUpdatesReadOnlyPropsWithoutVolumeCallback(t *testing.T) {
	volCalled := false
	svc, err := StartMPRIS2(MPRISCallbacks{
		OnSetVolume: func(_ float64) { volCalled = true },
	})
	if err != nil {
		t.Skipf("no session D-Bus available: %v", err)
	}
	defer svc.Close()

	svc.UpdateState("Playing", "Test Track", "Artist", 12.5, 90.0, 0.42)
	if volCalled {
		t.Fatal("UpdateState must NOT fire OnSetVolume callback")
	}
	if status, err := svc.props.Get("org.mpris.MediaPlayer2.Player", "PlaybackStatus"); err != nil || status.Value() != "Playing" {
		t.Fatalf("expected PlaybackStatus=Playing, got %v err=%v", status, err)
	}
	svc.Close()
	// Calling after Close() must not panic.
	svc.UpdateState("Stopped", "", "", 0, 0, 0)
}
