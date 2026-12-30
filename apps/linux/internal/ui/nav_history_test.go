package ui

import (
	"testing"

	"github.com/xiaolai/scena/apps/linux/internal/models"
)

func TestNavHistoryStackBackForwardBranchAndCap(t *testing.T) {
	rHome := models.Route{Kind: "recently-enjoyed"}
	rCin := models.Route{Kind: "cinema"}
	rLib := models.Route{Kind: "local-media"}
	rPod := models.Route{Kind: "podcasts"}
	rWall := models.Route{Kind: "videowall"}

	h := newNavHistoryStack(rHome)
	if h.CanGoBack() || h.CanGoForward() {
		t.Fatal("expected empty stacks initially")
	}

	// Consecutive duplicate and settings routes must be ignored.
	h.Push(rHome)
	h.Push(models.Route{Kind: "settings"})
	if h.CanGoBack() {
		t.Fatal("duplicate/settings push must not add history")
	}

	h.Push(rCin)
	h.Push(rLib)
	if !h.CanGoBack() || h.CanGoForward() {
		t.Fatal("expected back enabled and forward disabled")
	}

	got, ok := h.Back()
	if !ok || got != rCin || !h.CanGoForward() {
		t.Fatalf("back 1: got=%+v ok=%v canFwd=%v", got, ok, h.CanGoForward())
	}
	got, ok = h.Back()
	if !ok || got != rHome || h.CanGoBack() {
		t.Fatalf("back 2: got=%+v ok=%v canBack=%v", got, ok, h.CanGoBack())
	}
	if _, ok := h.Back(); ok {
		t.Fatal("expected Back() false when empty")
	}

	got, ok = h.Forward()
	if !ok || got != rCin {
		t.Fatalf("forward 1: got=%+v ok=%v", got, ok)
	}

	// Branching clears forwardStack.
	h.Push(rPod)
	if h.CanGoForward() {
		t.Fatal("fresh Push must clear forwardStack")
	}

	// Verify bounded cap eviction.
	h2 := newNavHistoryStack(rHome)
	h2.maxEntries = 3
	h2.Push(rCin)
	h2.Push(rLib)
	h2.Push(rPod)
	h2.Push(rWall)
	count := 0
	for {
		if _, ok := h2.Back(); !ok {
			break
		}
		count++
	}
	if count != 3 {
		t.Fatalf("expected backStack capped at 3 entries, got %d", count)
	}
}
