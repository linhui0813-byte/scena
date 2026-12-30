package ui

import (
	"sync"
	"unsafe"

	"codeberg.org/puregotk/puregotk/v4/adw"
	"codeberg.org/puregotk/puregotk/v4/gio"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gobject"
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
