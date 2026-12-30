package state

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"syscall"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
)

// ChannelsStateStore manages shared channels-state.json strictly through Rust core channels_state.* ops.
type ChannelsStateStore struct {
	mu      sync.RWMutex
	kernel  *coreabi.Kernel
	path    string
	state   coreabi.ChannelsState
	corrupt string
	paused  bool
}

func defaultChannelsState() coreabi.ChannelsState {
	return coreabi.ChannelsState{
		SchemaVersion:     1,
		MasterEnabled:     true,
		EnabledIDs:        []string{},
		DisabledIDs:       []string{},
		SecretIDs:         []string{},
		PinnedIDs:         []string{},
		ChannelOrder:      []string{},
		ExtraAllowedHosts: map[string][]string{},
		CustomChannels:    []coreabi.WebChannelDescriptor{},
	}
}

func NewChannelsStateStore(kernel *coreabi.Kernel, configDir string, prefs *PreferencesStore, knownIDs []string) *ChannelsStateStore {
	s := &ChannelsStateStore{
		kernel: kernel,
		path:   filepath.Join(configDir, "channels-state.json"),
		state:  defaultChannelsState(),
	}
	s.load(prefs, knownIDs)
	return s
}

func (s *ChannelsStateStore) load(prefs *PreferencesStore, knownIDs []string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.kernel == nil {
		return
	}
	if err := s.withFileLock(func() error {
		res, err := s.kernel.LoadChannelsState(s.path, "", knownIDs, true)
		if err != nil {
			s.corrupt = err.Error()
			s.paused = true
			return nil
		}
		if res.Corrupt || res.UnsupportedFutureSchema {
			msg := "channels-state.json is unreadable or from a newer schema (writes paused)."
			if res.Error != nil && *res.Error != "" {
				msg = *res.Error
			}
			s.corrupt = msg
			s.paused = true
			s.state = res.State
			return nil
		}
		s.state = normalizeChannelsState(res.State)
		// Migrate flat legacy channel flags from preferences.json once when channels-state.json does not yet exist.
		if !res.Exists && prefs != nil {
			snap := prefs.Snapshot()
			if len(snap.DisabledChannelIDs) > 0 || len(snap.SecretChannelIDs) > 0 || len(snap.ExtraAllowedHosts) > 0 {
				delta := coreabi.ChannelsStateDelta{
					DisableIDs:           slices.Clone(snap.DisabledChannelIDs),
					AddSecretIDs:         slices.Clone(snap.SecretChannelIDs),
					AddExtraAllowedHosts: snap.ExtraAllowedHosts,
				}
				if merged, changed, mErr := s.kernel.MergeChannelsStateDelta(s.state, delta); mErr == nil && changed {
					s.state = normalizeChannelsState(merged)
					_ = s.kernel.SaveChannelsStateAtomic(s.path, s.state, false)
				}
			}
		}
		return nil
	}); err != nil {
		s.corrupt = err.Error()
		s.paused = true
	}
}

func normalizeChannelsState(st coreabi.ChannelsState) coreabi.ChannelsState {
	if st.EnabledIDs == nil {
		st.EnabledIDs = []string{}
	}
	if st.DisabledIDs == nil {
		st.DisabledIDs = []string{}
	}
	if st.SecretIDs == nil {
		st.SecretIDs = []string{}
	}
	if st.PinnedIDs == nil {
		st.PinnedIDs = []string{}
	}
	if st.ChannelOrder == nil {
		st.ChannelOrder = []string{}
	}
	if st.ExtraAllowedHosts == nil {
		st.ExtraAllowedHosts = map[string][]string{}
	}
	if st.CustomChannels == nil {
		st.CustomChannels = []coreabi.WebChannelDescriptor{}
	}
	return st
}

func (s *ChannelsStateStore) Path() string { return s.path }

func (s *ChannelsStateStore) CorruptError() string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.corrupt
}

func (s *ChannelsStateStore) Snapshot() coreabi.ChannelsState {
	s.mu.RLock()
	defer s.mu.RUnlock()
	cp := s.state
	cp.EnabledIDs = slices.Clone(s.state.EnabledIDs)
	cp.DisabledIDs = slices.Clone(s.state.DisabledIDs)
	cp.SecretIDs = slices.Clone(s.state.SecretIDs)
	cp.PinnedIDs = slices.Clone(s.state.PinnedIDs)
	cp.ChannelOrder = slices.Clone(s.state.ChannelOrder)
	cp.CustomChannels = slices.Clone(s.state.CustomChannels)
	cp.ExtraAllowedHosts = make(map[string][]string, len(s.state.ExtraAllowedHosts))
	for k, v := range s.state.ExtraAllowedHosts {
		cp.ExtraAllowedHosts[k] = slices.Clone(v)
	}
	return cp
}

func (s *ChannelsStateStore) withFileLock(fn func() error) error {
	dir := filepath.Dir(s.path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	lockPath := s.path + ".lock"
	f, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return err
	}
	defer f.Close()
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	defer func() { _ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN) }()
	return fn()
}

func (s *ChannelsStateStore) reloadLocked() (coreabi.ChannelsState, error) {
	res, err := s.kernel.LoadChannelsState(s.path, "", nil, false)
	if err != nil {
		return coreabi.ChannelsState{}, err
	}
	if res.Corrupt || res.UnsupportedFutureSchema {
		msg := "channels-state.json is unreadable or from a newer schema (writes paused)."
		if res.Error != nil && *res.Error != "" {
			msg = *res.Error
		}
		s.corrupt = msg
		s.paused = true
		return coreabi.ChannelsState{}, fmt.Errorf("channels-state writes paused (fail-closed): %s", msg)
	}
	if res.Exists {
		return normalizeChannelsState(res.State), nil
	}
	return normalizeChannelsState(s.state), nil
}

func (s *ChannelsStateStore) ApplyDelta(delta coreabi.ChannelsStateDelta) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.paused {
		return fmt.Errorf("channels-state writes paused (fail-closed): %s", s.corrupt)
	}
	if s.kernel == nil {
		return fmt.Errorf("Rust core kernel unavailable")
	}
	return s.withFileLock(func() error {
		fresh, err := s.reloadLocked()
		if err != nil {
			return err
		}
		next, changed, err := s.kernel.MergeChannelsStateDelta(fresh, delta)
		if err != nil {
			return err
		}
		next = normalizeChannelsState(next)
		if !changed {
			s.state = next
			return nil
		}
		if err := s.kernel.SaveChannelsStateAtomic(s.path, next, false); err != nil {
			return err
		}
		s.state = next
		return nil
	})
}

func (s *ChannelsStateStore) MasterEnabled() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.state.MasterEnabled
}

func (s *ChannelsStateStore) SetMasterEnabled(enabled bool) error {
	return s.ApplyDelta(coreabi.ChannelsStateDelta{MasterEnabled: &enabled})
}

func (s *ChannelsStateStore) IsChannelEnabled(channelID string) bool {
	s.mu.RLock()
	st := s.state
	k := s.kernel
	s.mu.RUnlock()
	if k != nil {
		if eff, err := k.EffectiveChannelEnabled(st, channelID, true, nil); err == nil {
			return eff.Enabled
		}
	}
	return st.MasterEnabled && !slices.Contains(st.DisabledIDs, channelID)
}

func (s *ChannelsStateStore) IsChannelVisible(channelID string, secretRevealed bool) bool {
	s.mu.RLock()
	st := s.state
	k := s.kernel
	s.mu.RUnlock()
	if k != nil {
		if eff, err := k.EffectiveChannelEnabled(st, channelID, secretRevealed, nil); err == nil {
			return eff.Visible
		}
	}
	if !st.MasterEnabled || slices.Contains(st.DisabledIDs, channelID) {
		return false
	}
	if slices.Contains(st.SecretIDs, channelID) && !secretRevealed {
		return false
	}
	return true
}

func (s *ChannelsStateStore) SetChannelEnabled(channelID string, enabled bool) error {
	if enabled {
		return s.ApplyDelta(coreabi.ChannelsStateDelta{EnableIDs: []string{channelID}})
	}
	return s.ApplyDelta(coreabi.ChannelsStateDelta{DisableIDs: []string{channelID}})
}

func (s *ChannelsStateStore) IsChannelSecret(channelID string) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return slices.Contains(s.state.SecretIDs, channelID)
}

func (s *ChannelsStateStore) SetChannelSecret(channelID string, secret bool) error {
	if secret {
		return s.ApplyDelta(coreabi.ChannelsStateDelta{AddSecretIDs: []string{channelID}})
	}
	return s.ApplyDelta(coreabi.ChannelsStateDelta{RemoveSecretIDs: []string{channelID}})
}

func (s *ChannelsStateStore) IsChannelPinned(channelID string) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return slices.Contains(s.state.PinnedIDs, channelID)
}

func (s *ChannelsStateStore) SetChannelPinned(channelID string, pinned bool) error {
	if pinned {
		return s.ApplyDelta(coreabi.ChannelsStateDelta{PinIDs: []string{channelID}})
	}
	return s.ApplyDelta(coreabi.ChannelsStateDelta{UnpinIDs: []string{channelID}})
}

func (s *ChannelsStateStore) MoveChannel(channelID string, dir int, allIDs []string) error {
	st := s.Snapshot()
	order := buildCompleteOrder(st.ChannelOrder, allIDs)
	idx := slices.Index(order, channelID)
	if idx < 0 {
		return nil
	}
	target := idx + dir
	if target < 0 || target >= len(order) {
		return nil
	}
	order[idx], order[target] = order[target], order[idx]
	return s.ApplyDelta(coreabi.ChannelsStateDelta{ChannelOrder: order})
}

func buildCompleteOrder(existing, allIDs []string) []string {
	seen := map[string]bool{}
	out := make([]string, 0, len(existing)+len(allIDs))
	for _, id := range existing {
		if id != "" && !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	for _, id := range allIDs {
		if id != "" && !seen[id] {
			seen[id] = true
			out = append(out, id)
		}
	}
	return out
}

func (s *ChannelsStateStore) GetExtraAllowedHosts(channelID string) []string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return slices.Clone(s.state.ExtraAllowedHosts[channelID])
}

func (s *ChannelsStateStore) AddExtraAllowedHost(channelID, host string) error {
	host = strings.TrimSpace(strings.ToLower(host))
	if host == "" {
		return nil
	}
	return s.ApplyDelta(coreabi.ChannelsStateDelta{
		AddExtraAllowedHosts: map[string][]string{channelID: {host}},
	})
}

func (s *ChannelsStateStore) RemoveExtraAllowedHost(channelID, host string) error {
	host = strings.TrimSpace(strings.ToLower(host))
	if host == "" {
		return nil
	}
	return s.ApplyDelta(coreabi.ChannelsStateDelta{
		RemoveExtraAllowedHosts: map[string][]string{channelID: {host}},
	})
}

func (s *ChannelsStateStore) AddCustomChannel(desc coreabi.WebChannelDescriptor, existingIDs, existingStoreIDs, reservedIDs []string) (coreabi.WebChannelDescriptor, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.paused {
		return coreabi.WebChannelDescriptor{}, fmt.Errorf("channels-state writes paused (fail-closed): %s", s.corrupt)
	}
	if s.kernel == nil {
		return coreabi.WebChannelDescriptor{}, fmt.Errorf("Rust core kernel unavailable")
	}
	var validated coreabi.WebChannelDescriptor
	err := s.withFileLock(func() error {
		fresh, err := s.reloadLocked()
		if err != nil {
			return err
		}
		mergedIDs := slices.Clone(existingIDs)
		mergedStores := slices.Clone(existingStoreIDs)
		for _, c := range fresh.CustomChannels {
			if !slices.ContainsFunc(mergedIDs, func(x string) bool { return strings.EqualFold(x, c.ID) }) {
				mergedIDs = append(mergedIDs, c.ID)
			}
			if c.IsolatedDataStoreID != "" && !slices.ContainsFunc(mergedStores, func(x string) bool { return strings.EqualFold(x, c.IsolatedDataStoreID) }) {
				mergedStores = append(mergedStores, c.IsolatedDataStoreID)
			}
		}
		validated, err = s.kernel.ValidateChannelDescriptorForState(desc, mergedIDs, mergedStores, reservedIDs)
		if err != nil {
			return err
		}
		next, changed, err := s.kernel.MergeChannelsStateDelta(fresh, coreabi.ChannelsStateDelta{
			UpsertCustomChannels: []coreabi.WebChannelDescriptor{validated},
		})
		if err != nil {
			return err
		}
		next = normalizeChannelsState(next)
		if changed {
			if err := s.kernel.SaveChannelsStateAtomic(s.path, next, false); err != nil {
				return err
			}
		}
		s.state = next
		return nil
	})
	if err != nil {
		return coreabi.WebChannelDescriptor{}, err
	}
	return validated, nil
}

func (s *ChannelsStateStore) RemoveCustomChannel(channelID string) error {
	target := strings.TrimSpace(channelID)
	if target == "" {
		return fmt.Errorf("channel ID must not be empty")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.paused {
		return fmt.Errorf("channels-state writes paused (fail-closed): %s", s.corrupt)
	}
	if s.kernel == nil {
		return fmt.Errorf("Rust core kernel unavailable")
	}
	return s.withFileLock(func() error {
		fresh, err := s.reloadLocked()
		if err != nil {
			return err
		}
		var canonicalID string
		for _, c := range fresh.CustomChannels {
			if strings.EqualFold(c.ID, target) {
				canonicalID = c.ID
				break
			}
		}
		if canonicalID == "" {
			return fmt.Errorf("refusing to remove built-in or unknown channel %q (only custom channels can be removed)", target)
		}
		next, changed, err := s.kernel.MergeChannelsStateDelta(fresh, coreabi.ChannelsStateDelta{
			RemoveCustomChannelIDs: []string{canonicalID},
			RemoveChannelIDs:       []string{canonicalID},
		})
		if err != nil {
			return err
		}
		next = normalizeChannelsState(next)
		if changed {
			if err := s.kernel.SaveChannelsStateAtomic(s.path, next, false); err != nil {
				return err
			}
		}
		s.state = next
		return nil
	})
}
