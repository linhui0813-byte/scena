package state

import (
	"crypto/sha256"
	"fmt"
	"os"
	"strings"

	"github.com/xiaolai/scena/apps/linux/internal/coreabi"
	"github.com/xiaolai/scena/apps/linux/internal/models"
)

const (
	SharedDefaultProfileKey = "scena.profile:default"
	SharedSecretProfileKey  = "scena.profile:secret"
)

// DeterministicProfileUUID computes the RFC 4122 v5-formatted UUID matching Rust/Swift
// deterministicStoreUUID("scena.webchannel:" + normalizedKey).
func DeterministicProfileUUID(key string) string {
	normalized := "scena.webchannel:" + strings.ToLower(strings.TrimSpace(key))
	sum := sha256.Sum256([]byte(normalized))
	sum[6] = (sum[6] & 0x0F) | 0x50
	sum[8] = (sum[8] & 0x3F) | 0x80
	return fmt.Sprintf(
		"%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
		sum[0], sum[1], sum[2], sum[3],
		sum[4], sum[5],
		sum[6], sum[7],
		sum[8], sum[9],
		sum[10], sum[11], sum[12], sum[13], sum[14], sum[15],
	)
}

// ResolveSharedProfileUUIDs returns the Default & Secret profile UUIDs using Rust core when available.
func ResolveSharedProfileUUIDs(kernel *coreabi.Kernel) (defaultUUID, secretUUID string) {
	if kernel != nil {
		d, errD := kernel.DeterministicUUID(SharedDefaultProfileKey)
		s, errS := kernel.DeterministicUUID(SharedSecretProfileKey)
		if errD == nil && d != "" && errS == nil && s != "" {
			return d, s
		}
	}
	return DeterministicProfileUUID(SharedDefaultProfileKey), DeterministicProfileUUID(SharedSecretProfileKey)
}

// EffectiveProfileUUID resolves the active CEF request-context UUID under the Unified Shared Profile contract:
// secret ALWAYS wins (never demoted to an ordinary isolated profile);
// otherwise per-channel isolated override -> ch.DataStoreUUID; normal -> shared Default UUID.
func EffectiveProfileUUID(ch models.ChannelInfo, isSecret, useIsolated bool, defaultUUID, secretUUID string) (uuid, mode, label string) {
	if isSecret {
		return secretUUID, "secret", "Secret Profile"
	}
	if useIsolated {
		short := ch.DataStoreUUID
		if len(short) > 8 {
			short = short[:8]
		}
		return ch.DataStoreUUID, "isolated", "Isolated · " + short
	}
	return defaultUUID, "default", "Shared Default"
}

// DetectLegacyProfileDirs returns legacy per-channel UUID directory names under webchannelsRoot
// (excluding the unified Default and Secret profile directories) so migration notice is honest.
func DetectLegacyProfileDirs(webchannelsRoot, defaultUUID, secretUUID string) []string {
	entries, err := os.ReadDir(webchannelsRoot)
	if err != nil {
		return nil
	}
	var legacy []string
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		name := e.Name()
		if strings.HasPrefix(name, ".") {
			continue
		}
		if strings.EqualFold(name, defaultUUID) || strings.EqualFold(name, secretUUID) {
			continue
		}
		legacy = append(legacy, name)
	}
	return legacy
}
