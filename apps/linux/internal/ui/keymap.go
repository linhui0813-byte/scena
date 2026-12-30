package ui

import (
	"unicode/utf8"

	"codeberg.org/puregotk/puregotk/v4/gdk"
)

// CEF cef_event_flags_t bitmask values (include/internal/cef_types.h).
const (
	cefEventFlagShiftDown   = 1 << 1
	cefEventFlagControlDown = 1 << 2
	cefEventFlagAltDown     = 1 << 3
	cefEventFlagCommandDown = 1 << 7
)

// GDK keysyms used for keyboard translation (X11/GDK constants).
const (
	gdkKeyBackSpace  = 0xFF08
	gdkKeyTab        = 0xFF09
	gdkKeyISOLeftTab = 0xFE20
	gdkKeyReturn     = 0xFF0D
	gdkKeyEscape    = 0xFF1B
	gdkKeyDelete    = 0xFFFF
	gdkKeyHome      = 0xFF50
	gdkKeyLeft      = 0xFF51
	gdkKeyUp        = 0xFF52
	gdkKeyRight     = 0xFF53
	gdkKeyDown      = 0xFF54
	gdkKeyPageUp    = 0xFF55
	gdkKeyPageDown  = 0xFF56
	gdkKeyEnd       = 0xFF57
	gdkKeyInsert    = 0xFF63
	gdkKeyKPEnter   = 0xFF8D
	gdkKeyF1        = 0xFFBE
	gdkKeyF12       = 0xFFC9
)

// TranslateGDKKeyToCEF maps a GDK keyval, Unicode rune, and modifier mask into Windows VK code,
// UTF-8 character text (including non-ASCII / CJK), and CEF event modifier flags (P0-5).
func TranslateGDKKeyToCEF(keyval uint32, unicodeRune rune, state uint32) (vk int, text string, mods int) {
	if (state & uint32(gdk.ShiftMaskValue)) != 0 {
		mods |= cefEventFlagShiftDown
	}
	if (state & uint32(gdk.ControlMaskValue)) != 0 {
		mods |= cefEventFlagControlDown
	}
	if (state & uint32(gdk.AltMaskValue)) != 0 {
		mods |= cefEventFlagAltDown
	}
	if (state & uint32(gdk.SuperMaskValue)) != 0 {
		mods |= cefEventFlagCommandDown
	}

	ctrlOrAlt := (mods & (cefEventFlagControlDown | cefEventFlagAltDown | cefEventFlagCommandDown)) != 0

	switch {
	case keyval >= 'a' && keyval <= 'z':
		vk = int('A' + (keyval - 'a'))
	case keyval >= 'A' && keyval <= 'Z':
		vk = int(keyval)
	case keyval >= '0' && keyval <= '9':
		vk = int(keyval)
	case keyval == ' ':
		vk = 0x20
		if !ctrlOrAlt {
			text = " "
		}
		return vk, text, mods
	case keyval == gdkKeyBackSpace:
		return 0x08, "", mods
	case keyval == gdkKeyTab || keyval == gdkKeyISOLeftTab:
		return 0x09, "", mods
	case keyval == gdkKeyReturn || keyval == gdkKeyKPEnter:
		if !ctrlOrAlt {
			return 0x0D, "\r", mods
		}
		return 0x0D, "", mods
	case keyval == gdkKeyEscape:
		return 0x1B, "", mods
	case keyval == gdkKeyPageUp:
		return 0x21, "", mods
	case keyval == gdkKeyPageDown:
		return 0x22, "", mods
	case keyval == gdkKeyEnd:
		return 0x23, "", mods
	case keyval == gdkKeyHome:
		return 0x24, "", mods
	case keyval == gdkKeyLeft:
		return 0x25, "", mods
	case keyval == gdkKeyUp:
		return 0x26, "", mods
	case keyval == gdkKeyRight:
		return 0x27, "", mods
	case keyval == gdkKeyDown:
		return 0x28, "", mods
	case keyval == gdkKeyInsert:
		return 0x2D, "", mods
	case keyval == gdkKeyDelete:
		return 0x2E, "", mods
	case keyval >= gdkKeyF1 && keyval <= gdkKeyF12:
		return 0x70 + int(keyval-gdkKeyF1), "", mods
	case keyval == '-' || keyval == '_':
		vk = 0xBD
	case keyval == '=' || keyval == '+':
		vk = 0xBB
	case keyval == '[' || keyval == '{':
		vk = 0xDB
	case keyval == ']' || keyval == '}':
		vk = 0xDD
	case keyval == '\\' || keyval == '|':
		vk = 0xDC
	case keyval == ';' || keyval == ':':
		vk = 0xBA
	case keyval == '\'' || keyval == '"':
		vk = 0xDE
	case keyval == ',' || keyval == '<':
		vk = 0xBC
	case keyval == '.' || keyval == '>':
		vk = 0xBE
	case keyval == '/' || keyval == '?':
		vk = 0xBF
	case keyval == '`' || keyval == '~':
		vk = 0xC0
	}

	if !ctrlOrAlt && unicodeRune >= 0x20 && unicodeRune != 0x7F && utf8.ValidRune(unicodeRune) {
		text = string(unicodeRune)
	}
	return vk, text, mods
}
