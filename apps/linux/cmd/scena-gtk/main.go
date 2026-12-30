package main

import (
	"os"
	"runtime"

	"github.com/xiaolai/scena/apps/linux/internal/ui"
)

func main() {
	if handled, code := ui.HandleHeadlessCLI(os.Args[1:]); handled {
		os.Exit(code)
	}

	runtime.LockOSThread()

	opts, _ := ui.ParseLaunchOptions(os.Args[1:])
	// Always preserve ALL flags alongside positional filenames for both primary & forwarded runs.
	gtkArgs := append([]string{os.Args[0]}, os.Args[1:]...)
	app := ui.NewAppController(opts)
	os.Exit(app.Run(gtkArgs))
}
