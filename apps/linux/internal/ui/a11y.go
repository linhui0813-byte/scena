package ui

import "codeberg.org/puregotk/puregotk/v4/gtk"

type accessibleTarget interface {
	UpdateProperty(gtk.AccessibleProperty, ...interface{})
}

// setA11yLabel applies a GtkAccessible label property safely for AT-SPI / screen readers.
func setA11yLabel(a accessibleTarget, label string) {
	if a == nil || label == "" {
		return
	}
	a.UpdateProperty(gtk.AccessiblePropertyLabelValue, label, -1)
}

// setA11yDesc applies a GtkAccessible description property safely.
func setA11yDesc(a accessibleTarget, desc string) {
	if a == nil || desc == "" {
		return
	}
	a.UpdateProperty(gtk.AccessiblePropertyDescriptionValue, desc, -1)
}
