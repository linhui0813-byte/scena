//go:build !(linux && amd64)

package coreabi

import (
	"runtime"
	"unsafe"

	"codeberg.org/puregotk/purego"
)

// On AAPCS64 (arm64), structs > 16 bytes are passed via pointer to a caller-owned copy in x0.
func freeSpinaBuf(sym uintptr, buf SpinaBuf) {
	if sym == 0 || buf.Ptr == 0 {
		return
	}
	cp := buf
	purego.SyscallN(sym, uintptr(unsafe.Pointer(&cp)))
	runtime.KeepAlive(&cp)
}
