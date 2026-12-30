package ui

import (
	"os"

	"codeberg.org/puregotk/puregotk/v4/gdk"
	"codeberg.org/puregotk/puregotk/v4/glib"
	"codeberg.org/puregotk/puregotk/v4/gtk"
	"github.com/xiaolai/scena/apps/linux/internal/mpv"
)

// VideoSurface provides a GPU-accelerated GtkGLArea path for libmpv (MPV_RENDER_API_TYPE_OPENGL)
// with automatic fallback to MPV_RENDER_API_TYPE_SW (GtkPicture + GdkMemoryTexture) when GL is unavailable.
type VideoSurface struct {
	Stack     *gtk.Stack
	GLArea    *gtk.GLArea
	Picture   *gtk.Picture
	player    *mpv.Player
	useGL     bool
	swMode    bool
	onRealize func(gtk.Widget)
	onUnreal  func(gtk.Widget)
	onRender  func(gtk.GLArea, uintptr) bool
}

// NewVideoSurface binds a libmpv player to GtkGLArea + fallback GtkPicture.
func NewVideoSurface(p *mpv.Player) *VideoSurface {
	vs := &VideoSurface{player: p}
	stack := gtk.NewStack()
	stack.SetVexpand(true)
	stack.SetHexpand(true)
	vs.Stack = stack

	pic := gtk.NewPicture()
	pic.SetCanShrink(true)
	pic.SetHexpand(true)
	pic.SetVexpand(true)
	pic.SetContentFit(gtk.ContentFitContainValue)
	vs.Picture = pic

	forceSW := os.Getenv("SCENA_FORCE_SW_RENDER") == "1"
	if !forceSW {
		glArea := gtk.NewGLArea()
		glArea.SetAutoRender(false)
		glArea.SetHasDepthBuffer(false)
		glArea.SetHasStencilBuffer(false)
		glArea.SetHexpand(true)
		glArea.SetVexpand(true)
		vs.GLArea = glArea

		vs.onRealize = func(_ gtk.Widget) {
			if vs.player == nil || vs.GLArea == nil {
				return
			}
			vs.GLArea.MakeCurrent()
			if vs.GLArea.GetError() != nil {
				vs.enableSWFallback()
				return
			}
			if err := vs.player.InitGL(); err != nil {
				vs.enableSWFallback()
				return
			}
			vs.useGL = true
			vs.swMode = false
			vs.Stack.SetVisibleChildName("gl")
		}
		vs.onUnreal = func(_ gtk.Widget) {
			if vs.player != nil && vs.useGL {
				if vs.GLArea != nil {
					vs.GLArea.MakeCurrent()
				}
				vs.player.DestroyRenderContext()
			}
			vs.useGL = false
		}
		vs.onRender = func(area gtk.GLArea, _ uintptr) bool {
			if !vs.useGL || vs.player == nil {
				return false
			}
			scale := int(area.GetScaleFactor())
			if scale < 1 {
				scale = 1
			}
			w := int(area.GetWidth()) * scale
			h := int(area.GetHeight()) * scale
			fbo := mpv.CurrentGLFramebuffer()
			return vs.player.RenderGL(fbo, w, h)
		}

		glArea.ConnectRealize(&vs.onRealize)
		glArea.ConnectUnrealize(&vs.onUnreal)
		glArea.ConnectRender(&vs.onRender)
		stack.AddNamed(&glArea.Widget, "gl")
	}

	stack.AddNamed(&pic.Widget, "sw")
	if forceSW {
		vs.enableSWFallback()
	} else {
		// Initialize SW context lazily if not realized yet so early renders (e.g. snapshot mode) still succeed.
		stack.SetVisibleChildName("gl")
	}
	return vs
}

func (vs *VideoSurface) enableSWFallback() {
	vs.useGL = false
	vs.swMode = true
	if vs.player != nil {
		_ = vs.player.EnsureSW()
	}
	vs.Stack.SetVisibleChildName("sw")
}

// Present triggers either a GPU QueueRender or software GdkMemoryTexture upload cleanly.
func (vs *VideoSurface) Present(force bool) {
	if vs.player == nil {
		return
	}
	if vs.useGL && vs.GLArea != nil {
		if force || vs.player.NeedsRender() {
			vs.GLArea.QueueRender()
		}
		return
	}
	if !vs.swMode {
		// GL widget has not realized (e.g. headless/Cairo snapshot) -> fall back safely.
		vs.enableSWFallback()
	}
	rgba, w, h, stride, ok := vs.player.RenderFrame(force)
	if !ok || len(rgba) == 0 || w <= 0 || h <= 0 {
		return
	}
	bytes := glib.NewBytes(rgba, uint(len(rgba)))
	tex := gdk.NewMemoryTexture(int32(w), int32(h), gdk.MemoryR8g8b8a8Value, bytes, uint(stride))
	vs.Picture.SetPaintable(tex)
	tex.Unref()
	bytes.Unref()
}

func (vs *VideoSurface) IsGLActive() bool {
	return vs.useGL
}

func (vs *VideoSurface) Clear() {
	if vs.Picture != nil {
		var empty *gdk.MemoryTexture
		vs.Picture.SetPaintable(empty)
	}
}
