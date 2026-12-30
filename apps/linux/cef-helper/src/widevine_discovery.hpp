#pragma once

#include <string>
#include <vector>

namespace scena::widevine {

struct DiscoveryResult {
    bool found = false;
    std::string dir_path;
    std::string so_path;
    std::string source;
    std::string version;
    std::string security = "Software L3";
};

// Discovers runtime user-installed Widevine CDM only.
// ZERO Widevine binaries are ever bundled, downloaded, or embedded by Scena.
DiscoveryResult discover_cdm(const std::string& configured_path, const std::string& home_dir);

// Validates a specific directory containing libwidevinecdm.so (directly or under _platform_specific/linux_*).
DiscoveryResult validate_cdm_dir(const std::string& dir, const std::string& source);

}  // namespace scena::widevine
