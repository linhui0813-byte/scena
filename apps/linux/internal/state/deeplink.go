package state

import (
	"fmt"
	"net/url"
	"strings"

	"github.com/xiaolai/scena/apps/linux/internal/models"
)

// ParseDeepLink parses scena://route/<dest>[/<arg>] URIs fail-closed.
func ParseDeepLink(raw string) (models.Route, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return models.Route{}, fmt.Errorf("invalid deep link: %w", err)
	}
	if !strings.EqualFold(u.Scheme, "scena") {
		return models.Route{}, fmt.Errorf("unsupported scheme %q", u.Scheme)
	}
	if !strings.EqualFold(u.Host, "route") {
		return models.Route{}, fmt.Errorf("unsupported deep-link host %q", u.Host)
	}
	segs := strings.Split(strings.Trim(u.Path, "/"), "/")
	if len(segs) == 0 || segs[0] == "" {
		return models.Route{Kind: "recently-enjoyed", RawURL: raw}, nil
	}
	switch strings.ToLower(segs[0]) {
	case "recently-enjoyed", "home", "history":
		return models.Route{Kind: "recently-enjoyed", RawURL: raw}, nil
	case "cinema", "player":
		return models.Route{Kind: "cinema", RawURL: raw}, nil
	case "local-media", "library":
		return models.Route{Kind: "local-media", RawURL: raw}, nil
	case "podcasts":
		return models.Route{Kind: "podcasts", RawURL: raw}, nil
	case "videowall", "tubewall", "wall":
		return models.Route{Kind: "videowall", RawURL: raw}, nil
	case "settings", "preferences":
		return models.Route{Kind: "settings", RawURL: raw}, nil
	case "channel":
		if len(segs) < 2 || segs[1] == "" {
			return models.Route{}, fmt.Errorf("missing channel id in deep link")
		}
		return models.Route{Kind: "channel", ChannelID: segs[1], RawURL: raw}, nil
	default:
		return models.Route{}, fmt.Errorf("unknown route %q", segs[0])
	}
}
