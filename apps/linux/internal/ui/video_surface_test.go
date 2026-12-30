package ui

import "testing"

func TestVideoSurfaceSMPendingNeverFallsBackEarly(t *testing.T) {
	sm := newVideoSurfaceSM(false)
	if sm.state != videoStateGLPending || sm.backendLabel() != "pending" {
		t.Fatalf("expected initial glPending/pending, got state=%d label=%q", sm.state, sm.backendLabel())
	}
	// Repeated Present ticks before GtkGLArea realize MUST NOT fall back to SW!
	if qGL, rSW := sm.onPresent(false); qGL || rSW {
		t.Fatalf("expected (false,false) on Present(false) while glPending, got (%v,%v)", qGL, rSW)
	}
	if qGL, rSW := sm.onPresent(true); qGL || rSW {
		t.Fatalf("expected (false,false) on Present(true) while glPending, got (%v,%v)", qGL, rSW)
	}
	if sm.state != videoStateGLPending || !sm.needsInitial {
		t.Fatalf("expected glPending with needsInitial=true, got state=%d needsInitial=%v", sm.state, sm.needsInitial)
	}

	// Realize succeeds -> transitions cleanly to glActive and signals immediate initial render.
	if !sm.onRealizeStart() {
		t.Fatal("expected onRealizeStart=true when not forceSW")
	}
	if !sm.onGLReady() {
		t.Fatal("expected onGLReady to report queued initial render")
	}
	if sm.state != videoStateGLActive || sm.backendLabel() != "opengl" {
		t.Fatalf("expected glActive/opengl, got state=%d label=%q", sm.state, sm.backendLabel())
	}
	if qGL, rSW := sm.onPresent(false); !qGL || rSW {
		t.Fatalf("expected (true,false) on Present while glActive, got (%v,%v)", qGL, rSW)
	}

	// Unrealize resets back to glPending so remap can re-realize GL cleanly.
	if !sm.onUnrealize() {
		t.Fatal("expected onUnrealize to report hadGL=true")
	}
	if sm.state != videoStateGLPending || sm.glRealized {
		t.Fatalf("expected glPending with glRealized=false after unrealize, got state=%d realized=%v", sm.state, sm.glRealized)
	}
}

func TestVideoSurfaceSMForceSWAndFailureFallback(t *testing.T) {
	// Explicit SCENA_FORCE_SW_RENDER=1 starts in swFallback immediately.
	forced := newVideoSurfaceSM(true)
	if forced.state != videoStateSWFallback || forced.backendLabel() != "sw" {
		t.Fatalf("expected initial swFallback/sw, got state=%d label=%q", forced.state, forced.backendLabel())
	}
	if forced.onRealizeStart() {
		t.Fatal("forceSW must never attempt GL realization")
	}
	if qGL, rSW := forced.onPresent(false); qGL || !rSW {
		t.Fatalf("expected (false,true) on Present in swFallback, got (%v,%v)", qGL, rSW)
	}

	// GL realization error transitions glPending -> swFallback honestly.
	sm := newVideoSurfaceSM(false)
	sm.onRealizeStart()
	sm.onGLFailed("init_gl_error=no context")
	if sm.state != videoStateSWFallback || sm.backendLabel() != "sw" || sm.swReason != "init_gl_error=no context" {
		t.Fatalf("unexpected fallback state: %+v", sm)
	}
	if qGL, rSW := sm.onPresent(false); qGL || !rSW {
		t.Fatalf("expected (false,true) after GL failure fallback, got (%v,%v)", qGL, rSW)
	}
}

func TestVideoSurfaceSMDetachPlayerAndCinemaSubtitle(t *testing.T) {
	sm := newVideoSurfaceSM(false)
	sm.onRealizeStart()
	sm.onGLReady()
	if !sm.onDetachPlayer() {
		t.Fatal("expected hadGL=true when detaching active player")
	}
	if sm.state != videoStateGLPending || !sm.glRealized {
		t.Fatalf("expected glPending while remaining realized after player detach, got %+v", sm)
	}
	if got := cinemaStageSubtitle("opengl"); got != "libmpv · opengl · hwdec=auto-safe" {
		t.Fatalf("unexpected opengl subtitle: %q", got)
	}
	if got := cinemaStageSubtitle("sw"); got != "libmpv · sw · hwdec=auto-safe" {
		t.Fatalf("unexpected sw subtitle: %q", got)
	}
	if got := cinemaStageSubtitle("pending"); got != "libmpv · pending · hwdec=auto-safe" {
		t.Fatalf("unexpected pending subtitle: %q", got)
	}
}
