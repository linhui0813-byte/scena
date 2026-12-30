package dbus

import (
	"bytes"
	"fmt"
	"image/color"
	"image/png"
	"os"
	"sync"

	"github.com/godbus/dbus/v5"
	"github.com/godbus/dbus/v5/introspect"
	"github.com/godbus/dbus/v5/prop"
	"github.com/xiaolai/scena/apps/linux/assets"
	"github.com/xiaolai/scena/apps/linux/internal/state"
)

// SNIChannelItem describes a quick-switch channel surfaced inside the tray menu.
type SNIChannelItem struct {
	Slug string
	Name string
}

// SNICallbacks connects StatusNotifierItem tray actions to the shell window.
type SNICallbacks struct {
	OnActivate    func()
	OnPrev        func()
	OnPlayPause   func()
	OnNext        func()
	OnMute        func()
	OnPreferences func()
	OnOpenChannel func(slug string)
	OnQuit        func()
}

// SNIService registers a StatusNotifierItem + com.canonical.dbusmenu on the session bus
// and automatically re-registers when org.kde.StatusNotifierWatcher appears or restarts.
type SNIService struct {
	mu            sync.Mutex
	conn          *dbus.Conn
	props         *prop.Properties
	cb            SNICallbacks
	bus           string
	iconName      string
	iconPixmap    []sniPixmap
	statusText    string
	quickChannels []SNIChannelItem
	menuRevision  uint32
	sigCh         chan *dbus.Signal
	done          chan struct{}
	closed        bool
}

type sniObject struct{ s *SNIService }

func (o sniObject) Activate(_, _ int32) *dbus.Error {
	if o.s.cb.OnActivate != nil {
		o.s.cb.OnActivate()
	}
	return nil
}

func (o sniObject) ContextMenu(_, _ int32) *dbus.Error {
	// Respect dbusmenu-capable tray hosts; only bump layout revision without forcing the window open.
	o.s.emitLayoutUpdated()
	return nil
}

func (o sniObject) SecondaryActivate(_, _ int32) *dbus.Error {
	if o.s.cb.OnPlayPause != nil {
		o.s.cb.OnPlayPause()
	}
	return nil
}

func (o sniObject) Scroll(_ int32, _ string) *dbus.Error { return nil }

type sniTooltip struct {
	IconName    string
	IconPixmap  []sniPixmap
	Title       string
	Description string
}

type sniPixmap struct {
	Width  int32
	Height int32
	Pixels []byte
}

type dbusMenu struct{ s *SNIService }

type menuLayout struct {
	ID       int32
	Props    map[string]dbus.Variant
	Children []dbus.Variant
}

func (m dbusMenu) GetLayout(parentID, _ int32, _ []string) (uint32, menuLayout, *dbus.Error) {
	m.s.mu.Lock()
	rev := m.s.menuRevision
	status := m.s.statusText
	chs := append([]SNIChannelItem(nil), m.s.quickChannels...)
	m.s.mu.Unlock()
	if rev == 0 {
		rev = 1
	}
	if parentID != 0 {
		return rev, menuLayout{ID: parentID, Props: map[string]dbus.Variant{}}, nil
	}
	if status == "" {
		status = state.Tr("app.tagline", "Media Theater")
	}
	children := []dbus.Variant{
		dbus.MakeVariant(menuLayout{ID: 10, Props: map[string]dbus.Variant{
			"label":   dbus.MakeVariant(status),
			"enabled": dbus.MakeVariant(false),
		}}),
		dbus.MakeVariant(menuLayout{ID: 11, Props: map[string]dbus.Variant{"type": dbus.MakeVariant("separator")}}),
		dbus.MakeVariant(menuLayout{ID: 20, Props: map[string]dbus.Variant{"label": dbus.MakeVariant("Previous")}}),
		dbus.MakeVariant(menuLayout{ID: 2, Props: map[string]dbus.Variant{"label": dbus.MakeVariant(state.Tr("tray.playPause", "Play / Pause"))}}),
		dbus.MakeVariant(menuLayout{ID: 21, Props: map[string]dbus.Variant{"label": dbus.MakeVariant("Next")}}),
		dbus.MakeVariant(menuLayout{ID: 22, Props: map[string]dbus.Variant{"label": dbus.MakeVariant("Mute / Unmute")}}),
	}
	if len(chs) > 0 {
		children = append(children, dbus.MakeVariant(menuLayout{ID: 30, Props: map[string]dbus.Variant{"type": dbus.MakeVariant("separator")}}))
		for i, ch := range chs {
			if i >= 5 {
				break
			}
			children = append(children, dbus.MakeVariant(menuLayout{
				ID:    int32(100 + i),
				Props: map[string]dbus.Variant{"label": dbus.MakeVariant(ch.Name)},
			}))
		}
	}
	children = append(children,
		dbus.MakeVariant(menuLayout{ID: 3, Props: map[string]dbus.Variant{"type": dbus.MakeVariant("separator")}}),
		dbus.MakeVariant(menuLayout{ID: 1, Props: map[string]dbus.Variant{"label": dbus.MakeVariant(state.Tr("tray.showWindow", "Show Scena"))}}),
		dbus.MakeVariant(menuLayout{ID: 5, Props: map[string]dbus.Variant{"label": dbus.MakeVariant(state.Tr("nav.settings", "Preferences…"))}}),
		dbus.MakeVariant(menuLayout{ID: 4, Props: map[string]dbus.Variant{"label": dbus.MakeVariant(state.Tr("tray.quit", "Quit Scena"))}}),
	)
	root := menuLayout{
		ID: 0,
		Props: map[string]dbus.Variant{
			"children-display": dbus.MakeVariant("submenu"),
		},
		Children: children,
	}
	return rev, root, nil
}

func (m dbusMenu) Event(id int32, eventID string, _ dbus.Variant, _ uint32) *dbus.Error {
	if eventID != "clicked" {
		return nil
	}
	if id >= 100 && id < 105 {
		m.s.mu.Lock()
		idx := int(id - 100)
		var slug string
		if idx >= 0 && idx < len(m.s.quickChannels) {
			slug = m.s.quickChannels[idx].Slug
		}
		m.s.mu.Unlock()
		if slug != "" && m.s.cb.OnOpenChannel != nil {
			m.s.cb.OnOpenChannel(slug)
		}
		return nil
	}
	switch id {
	case 1:
		if m.s.cb.OnActivate != nil {
			m.s.cb.OnActivate()
		}
	case 2:
		if m.s.cb.OnPlayPause != nil {
			m.s.cb.OnPlayPause()
		}
	case 20:
		if m.s.cb.OnPrev != nil {
			m.s.cb.OnPrev()
		}
	case 21:
		if m.s.cb.OnNext != nil {
			m.s.cb.OnNext()
		}
	case 22:
		if m.s.cb.OnMute != nil {
			m.s.cb.OnMute()
		}
	case 5:
		if m.s.cb.OnPreferences != nil {
			m.s.cb.OnPreferences()
		}
	case 4:
		if m.s.cb.OnQuit != nil {
			m.s.cb.OnQuit()
		}
	}
	return nil
}

func (m dbusMenu) AboutToShow(_ int32) (bool, *dbus.Error) { return false, nil }

func decodeSNIPixmap(raw []byte) (sniPixmap, error) {
	img, err := png.Decode(bytes.NewReader(raw))
	if err != nil {
		return sniPixmap{}, err
	}
	bounds := img.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	if w <= 0 || h <= 0 {
		return sniPixmap{}, fmt.Errorf("invalid icon dimensions: %dx%d", w, h)
	}
	// Freedesktop SNI IconPixmap uses network byte order (big-endian) ARGB32.
	pixels := make([]byte, w*h*4)
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			c := color.NRGBAModel.Convert(img.At(bounds.Min.X+x, bounds.Min.Y+y)).(color.NRGBA)
			off := (y*w + x) * 4
			pixels[off] = c.A
			pixels[off+1] = c.R
			pixels[off+2] = c.G
			pixels[off+3] = c.B
		}
	}
	return sniPixmap{
		Width:  int32(w),
		Height: int32(h),
		Pixels: pixels,
	}, nil
}

func defaultSNIPixmaps() []sniPixmap {
	sources := [][]byte{
		assets.ScenaIcon24PNG,
		assets.ScenaIcon32PNG,
		assets.ScenaIcon48PNG,
	}
	out := make([]sniPixmap, 0, len(sources))
	for _, raw := range sources {
		pm, err := decodeSNIPixmap(raw)
		if err != nil {
			continue
		}
		out = append(out, pm)
	}
	return out
}

func sniIconPayload() (string, []sniPixmap) {
	pixmaps := defaultSNIPixmaps()
	if len(pixmaps) > 0 {
		// Leave IconName empty when exporting IconPixmap so tray hosts such as
		// quickshell render the embedded ARGB32 icon rather than falling back to
		// a missing theme name or applying "-symbolic" masking.
		return "", pixmaps
	}
	return "scena", []sniPixmap{}
}

const sniIntrospectXML = `
<node>
  <interface name="org.kde.StatusNotifierItem">
    <method name="Activate"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/></method>
    <method name="ContextMenu"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/></method>
    <method name="SecondaryActivate"><arg name="x" type="i" direction="in"/><arg name="y" type="i" direction="in"/></method>
    <method name="Scroll"><arg name="delta" type="i" direction="in"/><arg name="orientation" type="s" direction="in"/></method>
    <property name="Category" type="s" access="read"/>
    <property name="Id" type="s" access="read"/>
    <property name="Title" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconName" type="s" access="read"/>
    <property name="IconPixmap" type="a(iiay)" access="read"/>
    <property name="Menu" type="o" access="read"/>
    <property name="ItemIsMenu" type="b" access="read"/>
    <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
  </interface>` + introspect.IntrospectDataString + `</node>`

// StartSNI registers Scena with org.kde.StatusNotifierWatcher and watches NameOwnerChanged.
func StartSNI(cb SNICallbacks) (*SNIService, error) {
	conn, err := dbus.ConnectSessionBus()
	if err != nil {
		return nil, err
	}
	iconName, iconPixmap := sniIconPayload()
	busName := fmt.Sprintf("org.kde.StatusNotifierItem-%d-1", os.Getpid())
	s := &SNIService{
		conn:       conn,
		cb:         cb,
		bus:        busName,
		iconName:   iconName,
		iconPixmap: iconPixmap,
		sigCh:      make(chan *dbus.Signal, 8),
		done:       make(chan struct{}),
	}
	path := dbus.ObjectPath("/StatusNotifierItem")
	menuPath := dbus.ObjectPath("/MenuBar")

	if err := conn.Export(sniObject{s: s}, path, "org.kde.StatusNotifierItem"); err != nil {
		_ = conn.Close()
		return nil, err
	}
	if err := conn.Export(introspect.Introspectable(sniIntrospectXML), path, "org.freedesktop.DBus.Introspectable"); err != nil {
		_ = conn.Close()
		return nil, err
	}
	if err := conn.Export(dbusMenu{s: s}, menuPath, "com.canonical.dbusmenu"); err != nil {
		_ = conn.Close()
		return nil, err
	}

	props, err := prop.Export(conn, path, prop.Map{
		"org.kde.StatusNotifierItem": {
			"Category":   {Value: "ApplicationStatus", Writable: false, Emit: prop.EmitTrue},
			"Id":         {Value: "com.scenaplayer.app", Writable: false, Emit: prop.EmitTrue},
			"Title":      {Value: "Scena", Writable: false, Emit: prop.EmitTrue},
			"Status":     {Value: "Active", Writable: false, Emit: prop.EmitTrue},
			"IconName":   {Value: iconName, Writable: false, Emit: prop.EmitTrue},
			"IconPixmap": {Value: iconPixmap, Writable: false, Emit: prop.EmitTrue},
			"Menu":       {Value: menuPath, Writable: false, Emit: prop.EmitTrue},
			"ItemIsMenu": {Value: false, Writable: false, Emit: prop.EmitTrue},
			"ToolTip":    {Value: sniTooltip{IconName: iconName, IconPixmap: iconPixmap, Title: state.Tr("app.name", "Scena"), Description: state.Tr("app.tagline", "Media Theater")}, Writable: false, Emit: prop.EmitTrue},
		},
	})
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	s.props = props
	if _, err := conn.RequestName(busName, dbus.NameFlagDoNotQueue); err != nil {
		_ = conn.Close()
		return nil, err
	}

	s.registerWithWatcher()
	_ = conn.AddMatchSignal(
		dbus.WithMatchInterface("org.freedesktop.DBus"),
		dbus.WithMatchMember("NameOwnerChanged"),
		dbus.WithMatchArg(0, "org.kde.StatusNotifierWatcher"),
	)
	conn.Signal(s.sigCh)
	go s.watchWatcherLoop()
	return s, nil
}

func (s *SNIService) registerWithWatcher() {
	s.mu.Lock()
	conn := s.conn
	bus := s.bus
	s.mu.Unlock()
	if conn == nil {
		return
	}
	watcher := conn.Object("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher")
	_ = watcher.Call("org.kde.StatusNotifierWatcher.RegisterStatusNotifierItem", 0, bus).Err
}

func (s *SNIService) watchWatcherLoop() {
	for {
		select {
		case <-s.done:
			return
		case sig := <-s.sigCh:
			if sig == nil || len(sig.Body) < 3 {
				continue
			}
			newOwner, ok := sig.Body[2].(string)
			if ok && newOwner != "" {
				s.registerWithWatcher()
			}
		}
	}
}

func (s *SNIService) safeSetProp(iface, name string, val any) {
	defer func() { _ = recover() }()
	s.props.SetMust(iface, name, val)
}

func (s *SNIService) SetQuickChannels(items []SNIChannelItem) {
	if s == nil {
		return
	}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	if len(items) > 5 {
		items = items[:5]
	}
	s.quickChannels = append([]SNIChannelItem(nil), items...)
	s.menuRevision++
	s.mu.Unlock()
	s.emitLayoutUpdated()
}

func (s *SNIService) emitLayoutUpdated() {
	s.mu.Lock()
	conn := s.conn
	rev := s.menuRevision
	closed := s.closed
	s.mu.Unlock()
	if closed || conn == nil {
		return
	}
	_ = conn.Emit(dbus.ObjectPath("/MenuBar"), "com.canonical.dbusmenu.LayoutUpdated", rev, int32(0))
}

func (s *SNIService) SetStatusText(desc string) {
	if s == nil {
		return
	}
	s.mu.Lock()
	if s.closed || s.props == nil {
		s.mu.Unlock()
		return
	}
	s.statusText = desc
	s.menuRevision++
	// Read-only ToolTip rejects Properties.Set with ErrReadOnly; use guarded SetMust.
	s.safeSetProp("org.kde.StatusNotifierItem", "ToolTip", sniTooltip{
		IconName:    s.iconName,
		IconPixmap:  s.iconPixmap,
		Title:       state.Tr("app.name", "Scena"),
		Description: desc,
	})
	s.mu.Unlock()
	s.emitLayoutUpdated()
}

func (s *SNIService) Close() {
	if s == nil {
		return
	}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	conn := s.conn
	bus := s.bus
	sigCh := s.sigCh
	s.conn = nil
	s.props = nil
	s.mu.Unlock()

	if conn != nil {
		conn.RemoveSignal(sigCh)
		close(s.done)
		_, _ = conn.ReleaseName(bus)
		_ = conn.Close()
	}
}
