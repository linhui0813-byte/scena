package assets

import "embed"

// Embedded multi-size hicolor PNG app icons exported as StatusNotifierItem
// IconPixmap payloads so uninstalled builds render Scena's real tray icon.
var (
	//go:embed icons/hicolor/24x24/apps/scena.png
	ScenaIcon24PNG []byte

	//go:embed icons/hicolor/32x32/apps/scena.png
	ScenaIcon32PNG []byte

	//go:embed icons/hicolor/48x48/apps/scena.png
	ScenaIcon48PNG []byte

	//go:embed ScenaReelFrames.png
	ScenaReelFramesPNG []byte

	//go:embed channel-symbols/*.svg
	ChannelSymbolsFS embed.FS
)
