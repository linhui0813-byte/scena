#include "widevine_discovery.hpp"
#include "ipc_protocol.hpp"

#include <filesystem>
#include <fstream>
#include <sstream>

namespace fs = std::filesystem;

namespace scena::widevine {

namespace {

std::string platform_subdir() {
#if defined(__aarch64__) || defined(_M_ARM64)
    return "_platform_specific/linux_arm64";
#else
    return "_platform_specific/linux_x64";
#endif
}

std::string read_manifest_version(const fs::path& dir) {
    fs::path manifest = dir / "manifest.json";
    std::ifstream in(manifest);
    if (!in.is_open()) return {};
    std::ostringstream ss;
    ss << in.rdbuf();
    return scena::ipc::extract_json_string(ss.str(), "version");
}

}  // namespace

DiscoveryResult validate_cdm_dir(const std::string& dir_str, const std::string& source) {
    DiscoveryResult res;
    if (dir_str.empty()) return res;

    fs::path dir(dir_str);
    std::error_code ec;
    if (dir.extension() == ".so") {
        dir = dir.parent_path();
    }
    if (!fs::is_directory(dir, ec)) return res;

    const std::vector<fs::path> candidates = {
        dir / "libwidevinecdm.so",
        dir / platform_subdir() / "libwidevinecdm.so",
    };
    for (const auto& so : candidates) {
        if (fs::is_regular_file(so, ec) && fs::file_size(so, ec) > 0) {
            res.found = true;
            res.dir_path = dir.string();
            res.so_path = so.string();
            res.source = source;
            res.version = read_manifest_version(dir);
            return res;
        }
    }
    return res;
}

DiscoveryResult discover_cdm(const std::string& configured_path, const std::string& home_dir) {
    if (!configured_path.empty()) {
        auto r = validate_cdm_dir(configured_path, "User configured");
        if (r.found) return r;
    }

    std::vector<std::pair<std::string, std::string>> candidates;
    if (!home_dir.empty()) {
        candidates.emplace_back(home_dir + "/.local/share/scena/widevine", "Scena user directory");
    }
    candidates.emplace_back("/opt/google/chrome/WidevineCdm", "Google Chrome");
    candidates.emplace_back("/opt/brave.com/brave/WidevineCdm", "Brave");
    candidates.emplace_back("/opt/vivaldi/WidevineCdm", "Vivaldi");
    candidates.emplace_back("/usr/lib/chromium/WidevineCdm", "Chromium");
    candidates.emplace_back("/usr/lib/chromium-browser/WidevineCdm", "Chromium");

    if (!home_dir.empty()) {
        const std::vector<std::pair<std::string, std::string>> profiles = {
            {home_dir + "/.config/google-chrome/WidevineCdm", "Google Chrome profile"},
            {home_dir + "/.config/chromium/WidevineCdm", "Chromium profile"},
            {home_dir + "/.config/BraveSoftware/Brave-Browser/WidevineCdm", "Brave profile"},
            {home_dir + "/.config/vivaldi/WidevineCdm", "Vivaldi profile"},
        };
        std::error_code ec;
        for (const auto& [base, src] : profiles) {
            candidates.emplace_back(base, src);
            if (fs::is_directory(base, ec)) {
                for (const auto& entry : fs::directory_iterator(base, ec)) {
                    if (entry.is_directory(ec)) {
                        candidates.emplace_back(entry.path().string(), src);
                    }
                }
            }
        }
        // Firefox GMP Widevine profile discovery (matches internal/cefclient/widevine.go).
        fs::path ff_root = fs::path(home_dir) / ".mozilla" / "firefox";
        if (fs::is_directory(ff_root, ec)) {
            for (const auto& prof : fs::directory_iterator(ff_root, ec)) {
                if (!prof.is_directory(ec)) continue;
                fs::path gmp = prof.path() / "gmp-widevinecdm";
                if (!fs::is_directory(gmp, ec)) continue;
                for (const auto& ver : fs::directory_iterator(gmp, ec)) {
                    if (ver.is_directory(ec)) {
                        candidates.emplace_back(ver.path().string(), "Firefox GMP");
                    }
                }
            }
        }
    }

    for (const auto& [dir, src] : candidates) {
        auto r = validate_cdm_dir(dir, src);
        if (r.found) return r;
    }
    return {};
}

}  // namespace scena::widevine
