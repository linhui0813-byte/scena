package coreabi

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"unsafe"

	"codeberg.org/puregotk/purego"
)

const ExpectedABIVersion uint32 = 1

// SpinaBuf matches the C ABI struct SpinaBuf { uint8_t *ptr; size_t len; size_t cap; }.
type SpinaBuf struct {
	Ptr uintptr
	Len uintptr
	Cap uintptr
}

// KernelError represents an error returned in a Rust core JSON envelope.
type KernelError struct {
	Code    string
	Message string
	Status  int32
}

func (e *KernelError) Error() string {
	if e.Status != 0 {
		return fmt.Sprintf("core[%s rc=%d]: %s", e.Code, e.Status, e.Message)
	}
	return fmt.Sprintf("core[%s]: %s", e.Code, e.Message)
}

type apiFuncs struct {
	abiVersion  func() uint32
	open        func(cfgPtr *byte, cfgLen uintptr, outHandle *uintptr, outBuf *SpinaBuf) int32
	dispatch    func(handle uintptr, cmdPtr *byte, cmdLen uintptr, outBuf *SpinaBuf) int32
	snapshot    func(handle uintptr, outBuf *SpinaBuf) int32
	pollEffects func(handle uintptr, maxItems uint32, outBuf *SpinaBuf) int32
	close       func(handle uintptr)
	bufFreeSym  uintptr
}

// Kernel wraps the 7 flat C ABI symbols exported by libscena_core.so via purego (CGO_ENABLED=0).
type Kernel struct {
	mu           sync.Mutex
	libHandle    uintptr
	resolvedPath string
	fn           apiFuncs
	handle       uintptr
	abiVersion   uint32
	closed       bool
}

// ResolveLibraryPath searches standard locations and SCENA_CORE_SO for libscena_core.so.
func ResolveLibraryPath() string {
	if env := os.Getenv("SCENA_CORE_SO"); env != "" {
		if st, err := os.Stat(env); err == nil && !st.IsDir() {
			return env
		}
	}

	candidates := make([]string, 0, 12)
	if exe, err := os.Executable(); err == nil {
		dir := filepath.Dir(exe)
		candidates = append(candidates,
			filepath.Join(dir, "libscena_core.so"),
			filepath.Join(dir, "..", "lib", "libscena_core.so"),
			filepath.Join(dir, "..", "lib", "scena", "libscena_core.so"),
		)
	}
	if wd, err := os.Getwd(); err == nil {
		cur := wd
		for i := 0; i < 6; i++ {
			candidates = append(candidates,
				filepath.Join(cur, "core", "target", "release", "libscena_core.so"),
				filepath.Join(cur, "core", "target", "debug", "libscena_core.so"),
				filepath.Join(cur, "apps", "linux", "build", "libscena_core.so"),
			)
			parent := filepath.Dir(cur)
			if parent == cur {
				break
			}
			cur = parent
		}
	}
	candidates = append(candidates,
		"/usr/local/lib/libscena_core.so",
		"/usr/lib/libscena_core.so",
	)
	for _, c := range candidates {
		if st, err := os.Stat(c); err == nil && !st.IsDir() {
			return c
		}
	}
	return ""
}

// Open loads libscena_core.so and opens a Rust SpinaKernelHandle.
func Open(libPath string, configJSON string) (*Kernel, error) {
	if libPath == "" {
		libPath = ResolveLibraryPath()
	}
	if libPath == "" {
		return nil, errors.New("libscena_core.so not found (set SCENA_CORE_SO or run scripts/build-linux.sh)")
	}

	lib, err := purego.Dlopen(libPath, purego.RTLD_NOW|purego.RTLD_LOCAL)
	if err != nil {
		return nil, fmt.Errorf("dlopen %s: %w", libPath, err)
	}

	k := &Kernel{
		libHandle:    lib,
		resolvedPath: libPath,
	}

	// Verify every symbol exists via Dlsym before RegisterLibFunc so missing symbols fail cleanly instead of panicking.
	requiredSyms := []string{
		"spina_kernel_abi_version",
		"spina_kernel_open",
		"spina_kernel_dispatch",
		"spina_kernel_snapshot",
		"spina_kernel_poll_effects",
		"spina_kernel_close",
		"spina_buf_free",
	}
	syms := make(map[string]uintptr, len(requiredSyms))
	for _, name := range requiredSyms {
		sym, dErr := purego.Dlsym(lib, name)
		if dErr != nil || sym == 0 {
			return nil, fmt.Errorf("missing required symbol %s in %s: %w", name, libPath, dErr)
		}
		syms[name] = sym
	}
	purego.RegisterFunc(&k.fn.abiVersion, syms["spina_kernel_abi_version"])
	purego.RegisterFunc(&k.fn.open, syms["spina_kernel_open"])
	purego.RegisterFunc(&k.fn.dispatch, syms["spina_kernel_dispatch"])
	purego.RegisterFunc(&k.fn.snapshot, syms["spina_kernel_snapshot"])
	purego.RegisterFunc(&k.fn.pollEffects, syms["spina_kernel_poll_effects"])
	purego.RegisterFunc(&k.fn.close, syms["spina_kernel_close"])
	k.fn.bufFreeSym = syms["spina_buf_free"]

	abi := k.fn.abiVersion()
	if abi != ExpectedABIVersion {
		return nil, fmt.Errorf("ABI mismatch: expected %d, got %d", ExpectedABIVersion, abi)
	}
	k.abiVersion = abi

	cfgBytes := []byte(configJSON)
	var cfgPtr *byte
	if len(cfgBytes) > 0 {
		cfgPtr = &cfgBytes[0]
	}

	var handle uintptr
	var outBuf SpinaBuf
	rc := k.fn.open(cfgPtr, uintptr(len(cfgBytes)), &handle, &outBuf)
	runtime.KeepAlive(cfgBytes)
	raw := k.copyAndFree(outBuf)
	if rc != 0 || handle == 0 {
		if handle != 0 {
			k.fn.close(handle)
		}
		return nil, parseEnvelopeError(raw, rc, "spina_kernel_open")
	}
	k.handle = handle
	return k, nil
}

func (k *Kernel) copyAndFree(buf SpinaBuf) []byte {
	if buf.Ptr == 0 {
		return nil
	}
	defer freeSpinaBuf(k.fn.bufFreeSym, buf)
	if buf.Len == 0 {
		return nil
	}
	// nolint:unsafeptr // C ABI buffer allocated by Rust and copied immediately before spina_buf_free.
	src := unsafe.Slice((*byte)(unsafe.Pointer(buf.Ptr)), int(buf.Len))
	out := make([]byte, len(src))
	copy(out, src)
	return out
}

func (k *Kernel) ABIVersion() uint32 {
	return k.abiVersion
}

func (k *Kernel) ResolvedPath() string {
	return k.resolvedPath
}

// Snapshot invokes spina_kernel_snapshot.
func (k *Kernel) Snapshot() (KernelSnapshot, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.closed || k.handle == 0 {
		return KernelSnapshot{}, errors.New("kernel closed")
	}
	var outBuf SpinaBuf
	rc := k.fn.snapshot(k.handle, &outBuf)
	raw := k.copyAndFree(outBuf)
	if rc != 0 {
		return KernelSnapshot{}, parseEnvelopeError(raw, rc, "spina_kernel_snapshot")
	}
	var snap KernelSnapshot
	if err := decodeEnvelopeData(raw, &snap); err != nil {
		return KernelSnapshot{}, err
	}
	return snap, nil
}

// PollEffects invokes spina_kernel_poll_effects.
func (k *Kernel) PollEffects(maxItems uint32) ([]json.RawMessage, error) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.closed || k.handle == 0 {
		return nil, errors.New("kernel closed")
	}
	var outBuf SpinaBuf
	rc := k.fn.pollEffects(k.handle, maxItems, &outBuf)
	raw := k.copyAndFree(outBuf)
	if rc != 0 {
		return nil, parseEnvelopeError(raw, rc, "spina_kernel_poll_effects")
	}
	var resp struct {
		Effects []json.RawMessage `json:"effects"`
	}
	if err := decodeEnvelopeData(raw, &resp); err != nil {
		return nil, err
	}
	return resp.Effects, nil
}

// Dispatch invokes spina_kernel_dispatch and unmarshals the envelope's data payload into out (if non-nil).
func (k *Kernel) Dispatch(op string, payload any, out any) error {
	if payload == nil {
		payload = map[string]any{}
	}
	cmd, err := json.Marshal(struct {
		Op      string `json:"op"`
		Payload any    `json:"payload"`
	}{
		Op:      op,
		Payload: payload,
	})
	if err != nil {
		return err
	}

	k.mu.Lock()
	defer k.mu.Unlock()
	if k.closed || k.handle == 0 {
		return errors.New("kernel closed")
	}

	var cmdPtr *byte
	if len(cmd) > 0 {
		cmdPtr = &cmd[0]
	}
	var outBuf SpinaBuf
	rc := k.fn.dispatch(k.handle, cmdPtr, uintptr(len(cmd)), &outBuf)
	runtime.KeepAlive(cmd)
	raw := k.copyAndFree(outBuf)
	if rc != 0 {
		return parseEnvelopeError(raw, rc, op)
	}
	if out == nil {
		var ignore json.RawMessage
		return decodeEnvelopeData(raw, &ignore)
	}
	return decodeEnvelopeData(raw, out)
}

// Close releases the Rust handle via spina_kernel_close.
func (k *Kernel) Close() {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.closed {
		return
	}
	k.closed = true
	if k.handle != 0 {
		k.fn.close(k.handle)
		k.handle = 0
	}
}

func decodeEnvelopeData(raw []byte, out any) error {
	var env struct {
		OK      bool            `json:"ok"`
		Code    string          `json:"code"`
		Message string          `json:"message"`
		Data    json.RawMessage `json:"data"`
	}
	if err := json.Unmarshal(raw, &env); err != nil {
		return fmt.Errorf("invalid kernel JSON envelope: %w", err)
	}
	if !env.OK {
		return &KernelError{Code: env.Code, Message: env.Message}
	}
	if out == nil || len(env.Data) == 0 {
		return nil
	}
	return json.Unmarshal(env.Data, out)
}

func parseEnvelopeError(raw []byte, rc int32, op string) error {
	var env struct {
		Code    string `json:"code"`
		Message string `json:"message"`
	}
	if err := json.Unmarshal(raw, &env); err == nil && env.Code != "" {
		return &KernelError{Code: env.Code, Message: fmt.Sprintf("%s: %s", op, env.Message), Status: rc}
	}
	return &KernelError{Code: "kernelError", Message: fmt.Sprintf("%s failed: %s", op, string(raw)), Status: rc}
}

// Typed domain wrappers.

func (k *Kernel) ValidateManifestJSON(manifestJSON []byte) (WebChannelDescriptor, error) {
	var payload json.RawMessage = manifestJSON
	var resp struct {
		Descriptor WebChannelDescriptor `json:"descriptor"`
	}
	if err := k.Dispatch("webchannel.validate_manifest", payload, &resp); err != nil {
		return WebChannelDescriptor{}, err
	}
	return resp.Descriptor, nil
}

func (k *Kernel) ValidateDescriptor(desc WebChannelDescriptor) (WebChannelDescriptor, error) {
	var resp struct {
		Descriptor WebChannelDescriptor `json:"descriptor"`
	}
	if err := k.Dispatch("webchannel.validate_manifest", desc, &resp); err != nil {
		return WebChannelDescriptor{}, err
	}
	return resp.Descriptor, nil
}

func (k *Kernel) DeterministicUUID(channelID string) (string, error) {
	var resp struct {
		UUID string `json:"uuid"`
	}
	if err := k.Dispatch("webchannel.deterministic_uuid", map[string]string{"channelID": channelID}, &resp); err != nil {
		return "", err
	}
	return resp.UUID, nil
}

func (k *Kernel) DecideNavigation(url string, desc WebChannelDescriptor, activeRegionID string, extraHosts []string) (NavigationDecisionResult, error) {
	if extraHosts == nil {
		extraHosts = []string{}
	}
	var regionPtr *string
	if activeRegionID != "" {
		regionPtr = &activeRegionID
	}
	var resp NavigationDecisionResult
	err := k.Dispatch("webchannel.decide_navigation", map[string]any{
		"url":                  url,
		"descriptor":           desc,
		"activeRegionID":       regionPtr,
		"isMainFrame":          true,
		"allowCommonAuthHosts": true,
		"extraAllowedHosts":    extraHosts,
	}, &resp)
	return resp, err
}

func (k *Kernel) ParseWatchURL(url, pageTitle, ogImageURL string, desc WebChannelDescriptor, subtitle, strategy string) (*ParsedWatchItem, error) {
	var resp struct {
		Item *ParsedWatchItem `json:"item"`
	}
	var ogPtr, subPtr, stratPtr *string
	if ogImageURL != "" {
		ogPtr = &ogImageURL
	}
	if subtitle != "" {
		subPtr = &subtitle
	}
	if strategy != "" {
		stratPtr = &strategy
	}
	err := k.Dispatch("webchannel.parse_watch_url", map[string]any{
		"url":             url,
		"pageTitle":       pageTitle,
		"ogImageURL":      ogPtr,
		"descriptor":      desc,
		"subtitle":        subPtr,
		"artworkStrategy": stratPtr,
	}, &resp)
	return resp.Item, err
}

func (k *Kernel) ResolveCover(desc *WebChannelDescriptor, url, policy, selectedRegionID string) (ResolvedCoverResult, error) {
	if policy == "" {
		policy = "none"
	}
	var regionPtr *string
	if selectedRegionID != "" {
		regionPtr = &selectedRegionID
	}
	var resp ResolvedCoverResult
	err := k.Dispatch("webchannel.resolve_cover", map[string]any{
		"descriptor":       desc,
		"url":              url,
		"policy":           policy,
		"selectedRegionID": regionPtr,
		"templates":        []WebChannelCoverURLTemplate{},
	}, &resp)
	return resp, err
}

func (k *Kernel) ParseSubtitle(text, format string) ([]SubtitleCue, error) {
	return k.ParseSubtitleBytes([]byte(text), format)
}

func (k *Kernel) ParseSubtitleBytes(raw []byte, format string) ([]SubtitleCue, error) {
	var resp struct {
		Cues []SubtitleCue `json:"cues"`
	}
	err := k.Dispatch("subtitle.parse", map[string]string{
		"dataBase64": base64.StdEncoding.EncodeToString(raw),
		"format":     format,
	}, &resp)
	return resp.Cues, err
}

func (k *Kernel) ParseMediaFilename(path string) (ParsedMediaFilename, error) {
	var resp ParsedMediaFilename
	err := k.Dispatch("media.parse_filename", map[string]any{
		"path": path,
	}, &resp)
	return resp, err
}

func (k *Kernel) ParseNFO(xml string) (NFOMetadata, error) {
	return k.ParseNFOBytes([]byte(xml))
}

func (k *Kernel) ParseNFOBytes(raw []byte) (NFOMetadata, error) {
	var resp NFOMetadata
	err := k.Dispatch("media.parse_nfo", map[string]string{
		"dataBase64": base64.StdEncoding.EncodeToString(raw),
	}, &resp)
	return resp, err
}

func (k *Kernel) ParsePodcastFeed(xml, feedURL string, allowLocal bool) (PodcastShow, error) {
	return k.ParsePodcastFeedBytes([]byte(xml), feedURL, allowLocal)
}

func (k *Kernel) ParsePodcastFeedBytes(raw []byte, feedURL string, allowLocal bool) (PodcastShow, error) {
	var resp PodcastShow
	err := k.Dispatch("podcast.parse_feed", map[string]any{
		"dataBase64":         base64.StdEncoding.EncodeToString(raw),
		"feedURL":            feedURL,
		"allowLocalFileURLs": allowLocal,
	}, &resp)
	return resp, err
}

func (k *Kernel) ParseOPML(xml string) ([]OPMLSubscription, error) {
	return k.ParseOPMLBytes([]byte(xml))
}

func (k *Kernel) ParseOPMLBytes(raw []byte) ([]OPMLSubscription, error) {
	var resp struct {
		Subscriptions []OPMLSubscription `json:"subscriptions"`
	}
	err := k.Dispatch("podcast.parse_opml", map[string]string{
		"dataBase64": base64.StdEncoding.EncodeToString(raw),
	}, &resp)
	return resp.Subscriptions, err
}

func (k *Kernel) LoadWatchHistory(filePath string, maxEntries int) (WatchHistoryLoadResult, error) {
	if maxEntries <= 0 {
		maxEntries = 200
	}
	var resp WatchHistoryLoadResult
	err := k.Dispatch("watch_history.load", map[string]any{
		"filePath":   filePath,
		"maxEntries": maxEntries,
	}, &resp)
	return resp, err
}

func (k *Kernel) SaveWatchHistoryAtomic(filePath string, doc WatchHistoryDocument) error {
	var resp struct {
		Saved bool `json:"saved"`
	}
	return k.Dispatch("watch_history.save_atomic", map[string]any{
		"filePath": filePath,
		"document": doc,
	}, &resp)
}

func (k *Kernel) CanonicalEntryID(kind, path, url, pluginID, contentID string) (string, error) {
	var resp CanonicalEntryIDResult
	err := k.Dispatch("watch_history.canonical_entry_id", map[string]any{
		"kind":      kind,
		"path":      emptyToNil(path),
		"url":       emptyToNil(url),
		"pluginId":  emptyToNil(pluginID),
		"contentId": emptyToNil(contentID),
	}, &resp)
	return resp.EntryID, err
}

func (k *Kernel) IsPathHidden(path string, hiddenFolders []string) (IsPathHiddenResult, error) {
	if hiddenFolders == nil {
		hiddenFolders = []string{}
	}
	var resp IsPathHiddenResult
	err := k.Dispatch("watch_history.is_path_hidden", map[string]any{
		"path":          path,
		"hiddenFolders": hiddenFolders,
	}, &resp)
	return resp, err
}

func (k *Kernel) GetIMDbStatus(dbPath string) (IMDbStatusResult, error) {
	var resp IMDbStatusResult
	err := k.Dispatch("ratings_imdb.status", map[string]string{"dbPath": dbPath}, &resp)
	return resp, err
}

func (k *Kernel) LookupIMDbRating(dbPath, tconst string) (IMDbLookupResult, error) {
	var resp IMDbLookupResult
	err := k.Dispatch("ratings_imdb.lookup", map[string]string{
		"dbPath": dbPath,
		"tconst": tconst,
	}, &resp)
	return resp, err
}

func emptyToNil(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}
