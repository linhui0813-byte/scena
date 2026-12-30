package mpv

import (
	"errors"
	"fmt"
	"runtime"
	"sync"
	"unsafe"
)

// Track describes a single audio or subtitle track reported by libmpv.
type Track struct {
	ID       int64
	Type     string
	Title    string
	Lang     string
	Selected bool
}

// StateSnapshot captures live playback telemetry without locking GTK widgets.
type StateSnapshot struct {
	Loaded   bool
	Paused   bool
	Position float64
	Duration float64
	Volume   float64
	Speed    float64
	Loop     bool
	Mute     bool
	MediaURI string
	LastErr  string
	EOF      bool
}

// EventOutcome reports end-of-file or load errors observed from mpv_wait_event.
type EventOutcome struct {
	EOF      bool
	ErrorMsg string
}

// Player wraps libmpv.so.2 with OpenGL (MPV_RENDER_API_TYPE_OPENGL) and automatic SW fallback (CGO_ENABLED=0).
type Player struct {
	mu        sync.Mutex
	fn        *apiFuncs
	lib       uintptr
	ctx       uintptr
	renderCtx uintptr
	useGL     bool
	width     int
	height    int
	frameBuf  []byte
	closed    bool
	mediaURI  string
	lastErr   string
	eofHit    bool
}

// NewCore initializes libmpv without creating a render context yet (caller invokes InitGL or EnsureSW).
func NewCore(width, height int) (*Player, error) {
	if width <= 0 {
		width = 640
	}
	if height <= 0 {
		height = 360
	}
	fn, lib, err := openLibMPV()
	if err != nil {
		return nil, err
	}
	ctx := fn.create()
	if ctx == 0 {
		return nil, errors.New("mpv_create returned null")
	}

	// Safe defaults: vo=libmpv, hwdec=auto-safe with SW fallback, quiet terminal, PipeWire/Pulse audio.
	opts := [][2]string{
		{"vo", "libmpv"},
		{"hwdec", "auto-safe"},
		{"keep-open", "yes"},
		{"sid", "no"}, // Scena renders Rust-parsed subtitle overlay cleanly above video.
		{"osd-level", "0"},
		{"input-default-bindings", "no"},
		{"input-vo-keyboard", "no"},
		{"volume-max", "150"},
		{"audio-display", "no"},
		{"terminal", "no"},
		{"msg-level", "all=error"},
	}
	for _, opt := range opts {
		_ = fn.setOptionString(ctx, opt[0], opt[1])
	}
	if rc := fn.initialize(ctx); rc < 0 {
		fn.terminateDestroy(ctx)
		return nil, fmt.Errorf("mpv_initialize: %s (%d)", fn.errorString(rc), rc)
	}

	return &Player{
		fn:       fn,
		lib:      lib,
		ctx:      ctx,
		width:    width,
		height:   height,
		frameBuf: make([]byte, width*height*4),
	}, nil
}

// New creates a libmpv player with hwdec=auto-safe (automatic SW fallback), vo=libmpv, and SW render context.
func New(width, height int) (*Player, error) {
	p, err := NewCore(width, height)
	if err != nil {
		return nil, err
	}
	if err := p.EnsureSW(); err != nil {
		p.Close()
		return nil, err
	}
	return p, nil
}

// InitGL creates an MPV_RENDER_API_TYPE_OPENGL render context on the caller's current OpenGL context.
func (p *Player) InitGL() error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.ctx == 0 {
		return errors.New("player closed")
	}
	if p.renderCtx != 0 && p.useGL {
		return nil
	}
	if err := loadGLLoader(); err != nil {
		return err
	}
	if p.renderCtx != 0 {
		p.fn.renderDestroy(p.renderCtx)
		p.renderCtx = 0
		p.useGL = false
	}
	apiType := cStringBytes("opengl")
	initParams := mpvOpenGLInitParams{
		GetProcAddress:    glProcCB,
		GetProcAddressCtx: 0,
	}
	params := []renderParam{
		{Type: mpvRenderParamAPIType, Data: uintptr(unsafe.Pointer(&apiType[0]))},
		{Type: mpvRenderParamOpenGLInitParams, Data: uintptr(unsafe.Pointer(&initParams))},
		{Type: mpvRenderParamInvalid, Data: 0},
	}
	var rctx uintptr
	rc := p.fn.renderCreate(&rctx, p.ctx, &params[0])
	runtime.KeepAlive(apiType)
	runtime.KeepAlive(initParams)
	runtime.KeepAlive(params)
	if rc < 0 || rctx == 0 {
		return fmt.Errorf("mpv_render_context_create(opengl): %s (%d)", p.fn.errorString(rc), rc)
	}
	p.renderCtx = rctx
	p.useGL = true
	return nil
}

// EnsureSW initializes MPV_RENDER_API_TYPE_SW as a fallback when no GL context is available.
func (p *Player) EnsureSW() error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.ctx == 0 {
		return errors.New("player closed")
	}
	if p.renderCtx != 0 && !p.useGL {
		return nil
	}
	if p.renderCtx != 0 {
		p.fn.renderDestroy(p.renderCtx)
		p.renderCtx = 0
		p.useGL = false
	}
	apiType := cStringBytes("sw")
	params := []renderParam{
		{Type: mpvRenderParamAPIType, Data: uintptr(unsafe.Pointer(&apiType[0]))},
		{Type: mpvRenderParamInvalid, Data: 0},
	}
	var rctx uintptr
	rc := p.fn.renderCreate(&rctx, p.ctx, &params[0])
	runtime.KeepAlive(apiType)
	runtime.KeepAlive(params)
	if rc < 0 || rctx == 0 {
		return fmt.Errorf("mpv_render_context_create(sw): %s (%d)", p.fn.errorString(rc), rc)
	}
	p.renderCtx = rctx
	p.useGL = false
	return nil
}

// DestroyRenderContext releases the render context (e.g. during GtkGLArea unrealize) without closing mpv.
func (p *Player) DestroyRenderContext() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.renderCtx != 0 {
		p.fn.renderDestroy(p.renderCtx)
		p.renderCtx = 0
		p.useGL = false
	}
}

func (p *Player) HasGL() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.useGL && p.renderCtx != 0
}

func (p *Player) NeedsRender() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.renderCtx == 0 {
		return false
	}
	return (p.fn.renderUpdate(p.renderCtx) & mpvRenderUpdateFrame) != 0
}

// RenderGL draws the current video frame directly into the specified OpenGL FBO.
func (p *Player) RenderGL(fbo int32, width, height int) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.renderCtx == 0 || !p.useGL || width <= 0 || height <= 0 {
		return false
	}
	target := mpvOpenGLFBO{FBO: fbo, W: int32(width), H: int32(height), InternalFormat: 0}
	flipY := int32(1)
	params := []renderParam{
		{Type: mpvRenderParamOpenGLFBO, Data: uintptr(unsafe.Pointer(&target))},
		{Type: mpvRenderParamFlipY, Data: uintptr(unsafe.Pointer(&flipY))},
		{Type: mpvRenderParamInvalid, Data: 0},
	}
	rc := p.fn.renderRender(p.renderCtx, &params[0])
	runtime.KeepAlive(target)
	runtime.KeepAlive(flipY)
	runtime.KeepAlive(params)
	return rc >= 0
}

// SetAudioFilter configures mpv's lavfi audio filter chain (used for 10-band EQ / Voice Clarity).
func (p *Player) SetAudioFilter(af string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.setStringLocked("af", af)
	}
}

// SetABLoop configures A/B loop timestamps (pass -1 to clear either point).
func (p *Player) SetABLoop(aSec, bSec float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	if aSec < 0 {
		p.setStringLocked("ab-loop-a", "no")
	} else {
		p.setDoubleLocked("ab-loop-a", aSec)
	}
	if bSec < 0 {
		p.setStringLocked("ab-loop-b", "no")
	} else {
		p.setDoubleLocked("ab-loop-b", bSec)
	}
}

func (p *Player) APIVersion() uint64 {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.fn == nil {
		return 0
	}
	return p.fn.clientAPIVersion()
}

func (p *Player) SetSize(width, height int) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if width < 64 {
		width = 64
	}
	if height < 64 {
		height = 64
	}
	if width == p.width && height == p.height {
		return
	}
	p.width = width
	p.height = height
	p.frameBuf = make([]byte, width*height*4)
}

func (p *Player) Load(uriOrPath string) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return errors.New("player closed")
	}
	p.lastErr = ""
	p.eofHit = false
	p.mediaURI = uriOrPath
	if err := p.fn.execCommand(p.ctx, "loadfile", uriOrPath, "replace"); err != nil {
		p.mediaURI = ""
		p.lastErr = err.Error()
		return err
	}
	return nil
}

// PollEvents drains non-blocking libmpv events so failed opens clear Loaded/MediaURI and EOF is surfaced.
func (p *Player) PollEvents() EventOutcome {
	p.mu.Lock()
	defer p.mu.Unlock()
	var out EventOutcome
	if p.closed || p.ctx == 0 {
		return out
	}
	for i := 0; i < 32; i++ {
		ptr := p.fn.waitEvent(p.ctx, 0)
		if ptr == 0 {
			break
		}
		ev := (*mpvEvent)(unsafe.Pointer(ptr)) // nolint:unsafeptr // C pointer valid until next mpv_wait_event.
		if ev.EventID == mpvEventNone {
			break
		}
		if ev.EventID == mpvEventIDEndFile && ev.Data != 0 {
			ef := (*mpvEventEndFile)(unsafe.Pointer(ev.Data)) // nolint:unsafeptr // C payload valid until next mpv_wait_event.
			switch ef.Reason {
			case mpvEndFileReasonError:
				msg := p.fn.errorString(ef.Error)
				if msg == "" {
					msg = fmt.Sprintf("mpv error %d", ef.Error)
				}
				p.mediaURI = ""
				p.lastErr = msg
				out.ErrorMsg = msg
			case mpvEndFileReasonEOF:
				p.eofHit = true
				out.EOF = true
			}
		} else if ev.EventID == mpvEventFileLoad {
			p.eofHit = false
		}
	}
	return out
}

func (p *Player) Stop() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	p.mediaURI = ""
	_ = p.fn.execCommand(p.ctx, "stop")
}

func (p *Player) TogglePause() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return true
	}
	paused := p.getFlagLocked("pause")
	next := !paused
	p.setFlagLocked("pause", next)
	return next
}

func (p *Player) SetPaused(paused bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.setFlagLocked("pause", paused)
	}
}

func (p *Player) SeekRelative(deltaSec float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		_ = p.fn.execCommand(p.ctx, "seek", fmt.Sprintf("%.2f", deltaSec), "relative")
	}
}

func (p *Player) SeekAbsolute(sec float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		if sec < 0 {
			sec = 0
		}
		_ = p.fn.execCommand(p.ctx, "seek", fmt.Sprintf("%.2f", sec), "absolute")
	}
}

func (p *Player) SetVolume(percent float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	if percent < 0 {
		percent = 0
	}
	if percent > 150 {
		percent = 150
	}
	p.setDoubleLocked("volume", percent)
}

func (p *Player) SetMute(mute bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.setFlagLocked("mute", mute)
	}
}

func (p *Player) SetSpeed(speed float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	if speed < 0.25 {
		speed = 0.25
	}
	if speed > 4.0 {
		speed = 4.0
	}
	p.setDoubleLocked("speed", speed)
}

func (p *Player) SetLoop(loop bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	val := "no"
	if loop {
		val = "inf"
	}
	_ = p.fn.setOptionString(p.ctx, "loop-file", val)
	p.setStringLocked("loop-file", val)
}

func (p *Player) SetAudioTrack(id int64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		p.setInt64Locked("aid", id)
	}
}

func (p *Player) SetSubtitleTrack(id int64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		if id <= 0 {
			p.setStringLocked("sid", "no")
		} else {
			p.setInt64Locked("sid", id)
		}
	}
}

func (p *Player) TrackCount() int64 {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return 0
	}
	return p.getInt64Locked("track-list/count")
}

func (p *Player) Tracks() []Track {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return nil
	}
	count := p.getInt64Locked("track-list/count")
	out := make([]Track, 0, count)
	for i := int64(0); i < count && i < 64; i++ {
		prefix := fmt.Sprintf("track-list/%d", i)
		out = append(out, Track{
			ID:       p.getInt64Locked(prefix + "/id"),
			Type:     p.getStringLocked(prefix + "/type"),
			Title:    p.getStringLocked(prefix + "/title"),
			Lang:     p.getStringLocked(prefix + "/lang"),
			Selected: p.getFlagLocked(prefix + "/selected"),
		})
	}
	return out
}

func (p *Player) Snapshot() StateSnapshot {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return StateSnapshot{}
	}
	loopStr := p.getStringLocked("loop-file")
	return StateSnapshot{
		Loaded:   p.mediaURI != "",
		Paused:   p.getFlagLocked("pause"),
		Position: p.getDoubleLocked("time-pos"),
		Duration: p.getDoubleLocked("duration"),
		Volume:   p.getDoubleLocked("volume"),
		Speed:    p.getDoubleLocked("speed"),
		Loop:     loopStr == "inf" || loopStr == "yes",
		Mute:     p.getFlagLocked("mute"),
		MediaURI: p.mediaURI,
		LastErr:  p.lastErr,
		EOF:      p.eofHit,
	}
}

// RenderFrame renders a new video frame via MPV_RENDER_API_TYPE_SW into RGBA bytes if updated (or force==true).
func (p *Player) RenderFrame(force bool) ([]byte, int, int, int, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed || p.renderCtx == 0 {
		return nil, 0, 0, 0, false
	}
	flags := p.fn.renderUpdate(p.renderCtx)
	if !force && (flags&mpvRenderUpdateFrame) == 0 {
		return nil, p.width, p.height, p.width * 4, false
	}

	w, h := p.width, p.height
	stride := w * 4
	if len(p.frameBuf) < stride*h {
		p.frameBuf = make([]byte, stride*h)
	}
	size := [2]int32{int32(w), int32(h)}
	swFmt := cStringBytes("rgba")
	cStride := uintptr(stride)
	params := []renderParam{
		{Type: mpvRenderParamSWSize, Data: uintptr(unsafe.Pointer(&size[0]))},
		{Type: mpvRenderParamSWFormat, Data: uintptr(unsafe.Pointer(&swFmt[0]))},
		{Type: mpvRenderParamSWStride, Data: uintptr(unsafe.Pointer(&cStride))},
		{Type: mpvRenderParamSWPointer, Data: uintptr(unsafe.Pointer(&p.frameBuf[0]))},
		{Type: mpvRenderParamInvalid, Data: 0},
	}
	rc := p.fn.renderRender(p.renderCtx, &params[0])
	runtime.KeepAlive(size)
	runtime.KeepAlive(swFmt)
	runtime.KeepAlive(cStride)
	runtime.KeepAlive(params)
	if rc < 0 {
		return nil, w, h, stride, false
	}
	out := make([]byte, stride*h)
	copy(out, p.frameBuf)
	return out, w, h, stride, true
}

func (p *Player) Close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	p.closed = true
	if p.renderCtx != 0 {
		p.fn.renderDestroy(p.renderCtx)
		p.renderCtx = 0
	}
	if p.ctx != 0 {
		p.fn.terminateDestroy(p.ctx)
		p.ctx = 0
	}
}

func (p *Player) getFlagLocked(name string) bool {
	var v int32
	if p.fn.getProperty(p.ctx, name, mpvFormatFlag, unsafe.Pointer(&v)) < 0 {
		return false
	}
	return v != 0
}

func (p *Player) setFlagLocked(name string, val bool) {
	var v int32
	if val {
		v = 1
	}
	_ = p.fn.setProperty(p.ctx, name, mpvFormatFlag, unsafe.Pointer(&v))
}

func (p *Player) getInt64Locked(name string) int64 {
	var v int64
	if p.fn.getProperty(p.ctx, name, mpvFormatInt64, unsafe.Pointer(&v)) < 0 {
		return 0
	}
	return v
}

func (p *Player) setInt64Locked(name string, val int64) {
	_ = p.fn.setProperty(p.ctx, name, mpvFormatInt64, unsafe.Pointer(&val))
}

func (p *Player) getDoubleLocked(name string) float64 {
	var v float64
	if p.fn.getProperty(p.ctx, name, mpvFormatDouble, unsafe.Pointer(&v)) < 0 {
		return 0
	}
	return v
}

func (p *Player) setDoubleLocked(name string, val float64) {
	_ = p.fn.setProperty(p.ctx, name, mpvFormatDouble, unsafe.Pointer(&val))
}

func (p *Player) getStringLocked(name string) string {
	ptr := p.fn.getPropertyStr(p.ctx, name)
	if ptr == 0 {
		return ""
	}
	defer p.fn.free(ptr)
	return goStringFromCPtr(ptr)
}

func (p *Player) setStringLocked(name, val string) {
	b := cStringBytes(val)
	ptr := uintptr(unsafe.Pointer(&b[0]))
	_ = p.fn.setProperty(p.ctx, name, mpvFormatString, unsafe.Pointer(&ptr))
	runtime.KeepAlive(b)
}
