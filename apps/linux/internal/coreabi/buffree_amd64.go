//go:build linux && amd64

package coreabi

import "codeberg.org/puregotk/purego"

// On SysV AMD64 ABI, SpinaBuf (24 bytes > 16) is MEMORY-class and passed at 0(SP), 8(SP), 16(SP),
// which correspond to args 7, 8, and 9 in purego's syscall15X trampoline.
func freeSpinaBuf(sym uintptr, buf SpinaBuf) {
	if sym == 0 || buf.Ptr == 0 {
		return
	}
	purego.SyscallN(sym, 0, 0, 0, 0, 0, 0, buf.Ptr, buf.Len, buf.Cap)
}
