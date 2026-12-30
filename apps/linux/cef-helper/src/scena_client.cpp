#include "scena_client.hpp"
#include "ipc_protocol.hpp"
#include "policy.hpp"

#include "include/cef_app.h"
#include "include/cef_cookie.h"

#include <algorithm>
#include <cctype>
#include <cstring>
#include <fcntl.h>
#include <sstream>
#include <sys/mman.h>
#include <unistd.h>

namespace scena::cef {

namespace {

std::string json_array(const std::vector<std::string>& items) {
    std::ostringstream oss;
    oss << '[';
    for (size_t i = 0; i < items.size(); ++i) {
        if (i > 0) oss << ',';
        oss << '"' << scena::ipc::json_escape(items[i]) << '"';
    }
    oss << ']';
    return oss.str();
}

}  // namespace

ScenaClient::ScenaClient(std::string shm_path, int width, int height, EventCallback emit)
    : shm_path_(std::move(shm_path)),
      width_(std::max(128, width)),
      height_(std::max(128, height)),
      emit_(std::move(emit)) {}

ScenaClient::~ScenaClient() {
    if (shm_ptr_ && shm_ptr_ != MAP_FAILED) {
        ::munmap(shm_ptr_, shm_size_);
    }
    if (shm_fd_ >= 0) {
        ::close(shm_fd_);
    }
}

void ScenaClient::SetPolicy(ChannelPolicy policy) {
    std::lock_guard<std::mutex> lock(mu_);
    policy_ = std::move(policy);
}

void ScenaClient::AddExtraAllowedHost(const std::string& host) {
    std::string h = scena::ipc::to_lower_ascii(host);
    if (h.empty()) return;
    std::lock_guard<std::mutex> lock(mu_);
    if (std::find(policy_.extra_allowed_hosts.begin(), policy_.extra_allowed_hosts.end(), h) ==
        policy_.extra_allowed_hosts.end()) {
        policy_.extra_allowed_hosts.push_back(h);
    }
}

void ScenaClient::Resize(int width, int height, float scale_factor) {
    CefRefPtr<CefBrowser> b;
    CefRefPtr<CefBrowser> popup;
    bool scale_changed = false;
    {
        std::lock_guard<std::mutex> lock(mu_);
        width_ = std::max(128, width);
        height_ = std::max(128, height);
        if (scale_factor > 0.0f) {
            float clamped = scena::policy::clamp_scale_factor(scale_factor);
            if (clamped != scale_factor_) {
                scale_factor_ = clamped;
                scale_changed = true;
            }
        }
        b = browser_;
        popup = popup_stack_.top(nullptr);
    }
    if (b) {
        if (scale_changed) b->GetHost()->NotifyScreenInfoChanged();
        b->GetHost()->WasResized();
    }
    if (popup) {
        if (scale_changed) popup->GetHost()->NotifyScreenInfoChanged();
        popup->GetHost()->WasResized();
    }
}

void ScenaClient::ClosePopup() {
    CefRefPtr<CefBrowser> popup;
    {
        std::lock_guard<std::mutex> lock(mu_);
        popup = popup_stack_.top(nullptr);
    }
    if (popup) {
        popup->GetHost()->CloseBrowser(true);
    }
}

CefRefPtr<CefBrowser> ScenaClient::GetBrowser() {
    std::lock_guard<std::mutex> lock(mu_);
    return browser_;
}

CefRefPtr<CefBrowser> ScenaClient::GetActiveInputBrowser() {
    std::lock_guard<std::mutex> lock(mu_);
    return popup_stack_.top(browser_);
}

void ScenaClient::ClearHostData(const std::vector<std::string>& hosts) {
    CefRefPtr<CefBrowser> b;
    {
        std::lock_guard<std::mutex> lock(mu_);
        b = browser_;
    }
    if (!b || !b->GetHost()) return;
    auto req_ctx = b->GetHost()->GetRequestContext();
    if (!req_ctx) return;
    auto cm = req_ctx->GetCookieManager(nullptr);
    if (!cm) return;
    for (const auto& h : hosts) {
        if (h.empty()) continue;
        std::string url = "https://" + h + "/";
        cm->DeleteCookies(url, "", nullptr);
        std::string www_url = "https://www." + h + "/";
        cm->DeleteCookies(www_url, "", nullptr);
    }
    // Strictly guard storage clear to owned non-shared hosts (never clear accounts.google.com / accounts.youtube.com etc.).
    bool storage_cleared = false;
    if (auto frame = b->GetMainFrame()) {
        std::string current = frame->GetURL().ToString();
        if (scena::policy::should_clear_origin_storage(current, hosts)) {
            frame->ExecuteJavaScript(
                "(() => { try { localStorage.clear(); sessionStorage.clear(); } catch (_) {} })();",
                frame->GetURL(), 0);
            storage_cleared = true;
        }
    }
    cm->FlushStore(nullptr);
    if (emit_) {
        std::ostringstream oss;
        oss << "{\"type\":\"session_cleared\",\"reason\":\""
            << (storage_cleared ? "cookies_and_storage" : "cookies_only") << "\"}";
        emit_(oss.str());
    }
}

void ScenaClient::SetColorScheme(bool dark_mode) {
    CefRefPtr<CefBrowser> b;
    {
        std::lock_guard<std::mutex> lock(mu_);
        dark_mode_ = dark_mode;
        b = browser_;
    }
    ApplyColorScheme(b, dark_mode);
}

void ScenaClient::ApplyColorScheme(CefRefPtr<CefBrowser> browser, bool dark_mode) {
    if (!browser || !browser->GetHost()) return;
    std::string scheme = dark_mode ? "dark" : "light";
    if (!policy_.dark_theme_scheme.empty() && dark_mode) {
        scheme = policy_.dark_theme_scheme;
    }
    std::string msg = "{\"id\":1,\"method\":\"Emulation.setEmulatedMedia\",\"params\":{\"features\":[{\"name\":\"prefers-color-scheme\",\"value\":\"" + scheme + "\"}]}}";
    browser->GetHost()->SendDevToolsMessage(msg.data(), msg.size());
    if (!policy_.user_agent.empty()) {
        std::string ua = "{\"id\":2,\"method\":\"Emulation.setUserAgentOverride\",\"params\":{\"userAgent\":\"" + scena::ipc::json_escape(policy_.user_agent) + "\"}}";
        browser->GetHost()->SendDevToolsMessage(ua.data(), ua.size());
    }
}

void ScenaClient::ApplyChannelHints(CefRefPtr<CefBrowser> browser, bool dark_mode) {
    if (!browser) return;
    auto frame = browser->GetMainFrame();
    if (!frame) return;
    if (dark_mode && !policy_.dark_theme_storage_js.empty()) {
        frame->ExecuteJavaScript(policy_.dark_theme_storage_js, frame->GetURL(), 0);
    }
    if (!policy_.custom_css.empty()) {
        std::string escaped = scena::ipc::json_escape(policy_.custom_css);
        std::string js = "(() => { if (document.getElementById('__scena_custom_css')) return; const s = document.createElement('style'); s.id='__scena_custom_css'; s.textContent=\"" + escaped + "\"; (document.head||document.documentElement).appendChild(s); })();";
        frame->ExecuteJavaScript(js, frame->GetURL(), 0);
    }
    if (!policy_.user_script.empty()) {
        frame->ExecuteJavaScript(policy_.user_script, frame->GetURL(), 0);
    }
}

bool ScenaClient::IsHostAllowed(const std::string& url, bool is_main_frame) const {
    return scena::policy::is_host_allowed(
        url,
        is_main_frame,
        policy_.allowed_hosts,
        policy_.auth_hosts,
        policy_.extra_allowed_hosts);
}

bool ScenaClient::EnsureShmMapped(size_t bytes) {
    if (shm_ptr_ && shm_size_ >= bytes) {
        return true;
    }
    if (shm_ptr_ && shm_ptr_ != MAP_FAILED) {
        ::munmap(shm_ptr_, shm_size_);
        shm_ptr_ = nullptr;
        shm_size_ = 0;
    }
    if (shm_fd_ < 0) {
        shm_fd_ = ::open(shm_path_.c_str(), O_RDWR | O_CREAT, 0600);
        if (shm_fd_ < 0) return false;
    }
    if (::ftruncate(shm_fd_, static_cast<off_t>(bytes)) != 0) {
        return false;
    }
    void* ptr = ::mmap(nullptr, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, shm_fd_, 0);
    if (ptr == MAP_FAILED) {
        return false;
    }
    shm_ptr_ = ptr;
    shm_size_ = bytes;
    return true;
}

void ScenaClient::GetViewRect(CefRefPtr<CefBrowser> /*browser*/, CefRect& rect) {
    std::lock_guard<std::mutex> lock(mu_);
    rect = CefRect(0, 0, width_, height_);
}

bool ScenaClient::GetScreenInfo(CefRefPtr<CefBrowser> /*browser*/, CefScreenInfo& screen_info) {
    std::lock_guard<std::mutex> lock(mu_);
    screen_info.device_scale_factor = scale_factor_;
    screen_info.rect = CefRect(0, 0, width_, height_);
    screen_info.available_rect = screen_info.rect;
    return true;
}

void ScenaClient::OnPaint(CefRefPtr<CefBrowser> browser,
                          PaintElementType type,
                          const RectList& /*dirtyRects*/,
                          const void* buffer,
                          int width,
                          int height) {
    if (type != PET_VIEW || !buffer || width <= 0 || height <= 0) return;
    size_t stride = static_cast<size_t>(width) * 4;
    size_t total = stride * static_cast<size_t>(height);
    {
        std::lock_guard<std::mutex> lock(mu_);
        CefRefPtr<CefBrowser> active = popup_stack_.top(browser_);
        if (active && browser && !browser->IsSame(active)) {
            return;
        }
        if (!EnsureShmMapped(total)) return;
        std::memcpy(shm_ptr_, buffer, total);
    }
    uint64_t seq = ++frame_seq_;
    std::ostringstream oss;
    oss << "{\"type\":\"frame\""
        << ",\"width\":" << width
        << ",\"height\":" << height
        << ",\"stride\":" << stride
        << ",\"shmPath\":\"" << scena::ipc::json_escape(shm_path_) << "\""
        << ",\"frameSeq\":" << seq << "}";
    if (emit_) emit_(oss.str());
}

bool ScenaClient::OnBeforeBrowse(CefRefPtr<CefBrowser> /*browser*/,
                                 CefRefPtr<CefFrame> frame,
                                 CefRefPtr<CefRequest> request,
                                 bool /*user_gesture*/,
                                 bool /*is_redirect*/) {
    if (!frame || !request) return false;
    bool is_main = frame->IsMain();
    std::string url = request->GetURL().ToString();
    bool allowed = false;
    {
        std::lock_guard<std::mutex> lock(mu_);
        allowed = IsHostAllowed(url, is_main);
    }
    if (!allowed) {
        if (is_main) {
            std::string host = scena::ipc::extract_host(url);
            std::ostringstream oss;
            oss << "{\"type\":\"blocked\""
                << ",\"url\":\"" << scena::ipc::json_escape(url) << "\""
                << ",\"blockedHost\":\"" << scena::ipc::json_escape(host) << "\""
                << ",\"reason\":\"Host outside channel allowlist\"}";
            if (emit_) emit_(oss.str());
        }
        return true;
    }
    return false;
}

std::string ScenaClient::BuildBridgeJS() const {
    std::ostringstream js;
    js << "(() => { if (window.__scenaMedia) return;"
       << "const titleSel = " << json_array(policy_.title_selectors) << ";"
       << "const subSel = " << json_array(policy_.sub_selectors) << ";"
       << "const imgSel = " << json_array(policy_.cover_selectors) << ";"
       << "function firstText(l){for(const s of l){try{const e=document.querySelector(s);if(e&&e.textContent&&e.textContent.trim())return e.textContent.trim();}catch(_){}}return '';}"
       << "function firstImg(l){for(const s of l){try{const e=document.querySelector(s);if(e&&e.src&&e.src.startsWith('https://'))return e.src;}catch(_){}}return '';}"
       << "function jsonLd(){for(const sc of document.querySelectorAll('script[type=\"application/ld+json\"]')){try{const d=JSON.parse(sc.textContent||'{}');const i=d.image||(d['@graph']&&d['@graph'][0]&&d['@graph'][0].image);if(typeof i==='string'&&i.startsWith('https://'))return i;if(i&&typeof i.url==='string'&&i.url.startsWith('https://'))return i.url;}catch(_){}}return '';}"
       << "window.__scenaMedia = { report() { try {"
       << "const ms = navigator.mediaSession && navigator.mediaSession.metadata;"
       << "const msArt = ms && ms.artwork && ms.artwork.length ? ms.artwork[ms.artwork.length-1].src : '';"
       << "const og = document.querySelector('meta[property=\"og:image\"]');"
       << "const ogUrl = og && og.content && og.content.startsWith('https://') ? og.content : '';"
       << "const ldUrl = jsonLd(); const domImg = firstImg(imgSel);"
       << "const art = (msArt&&msArt.startsWith('https://')?msArt:'') || ldUrl || ogUrl || domImg;"
       << "const strat = msArt ? 'media_session' : (ldUrl ? 'json_ld' : (ogUrl ? 'og_image' : (domImg ? 'dom_selector' : '')));"
       << "const payload = JSON.stringify({url:location.href,title:firstText(titleSel)||(ms&&ms.title)||document.title||'',subtitle:firstText(subSel)||(ms&&ms.artist)||'',ogImageURL:art,artworkStrategy:strat});"
       << "if (window.scenaMediaReport) window.scenaMediaReport(payload);"
       << "} catch (_) {} } };"
       << "const origPush = history.pushState, origReplace = history.replaceState;"
       << "history.pushState = function(){ const r = origPush.apply(this, arguments); setTimeout(()=>window.__scenaMedia.report(), 150); return r; };"
       << "history.replaceState = function(){ const r = origReplace.apply(this, arguments); setTimeout(()=>window.__scenaMedia.report(), 150); return r; };"
       << "window.addEventListener('popstate', ()=>setTimeout(()=>window.__scenaMedia.report(), 150));"
       << "document.addEventListener('play', ()=>setTimeout(()=>window.__scenaMedia.report(), 100), true);"
       << "document.addEventListener('pause', ()=>setTimeout(()=>window.__scenaMedia.report(), 100), true);"
       << "document.addEventListener('ended', ()=>setTimeout(()=>window.__scenaMedia.report(), 100), true);"
       << "window.__scenaMedia.report(); })();";
    return js.str();
}

void ScenaClient::OnAddressChange(CefRefPtr<CefBrowser> browser,
                                  CefRefPtr<CefFrame> frame,
                                  const CefString& /*url*/) {
    if (!frame || !browser) return;
    bool is_main_browser = false;
    std::string js;
    {
        std::lock_guard<std::mutex> lock(mu_);
        is_main_browser = browser_ && browser->IsSame(browser_);
        if (!scena::policy::should_emit_main_nav(is_main_browser, frame->IsMain())) {
            return;
        }
        js = BuildBridgeJS();
    }
    EmitNavState(browser);
    frame->ExecuteJavaScript(js, frame->GetURL(), 0);
}

void ScenaClient::EmitNavState(CefRefPtr<CefBrowser> browser) {
    if (!browser || !emit_) return;
    std::string url = browser->GetMainFrame() ? browser->GetMainFrame()->GetURL().ToString() : "";
    std::ostringstream oss;
    oss << "{\"type\":\"nav\""
        << ",\"url\":\"" << scena::ipc::json_escape(url) << "\""
        << ",\"canGoBack\":" << (browser->CanGoBack() ? "true" : "false")
        << ",\"canGoForward\":" << (browser->CanGoForward() ? "true" : "false") << "}";
    emit_(oss.str());
}

void ScenaClient::OnLoadEnd(CefRefPtr<CefBrowser> browser,
                            CefRefPtr<CefFrame> frame,
                            int /*httpStatusCode*/) {
    if (!frame || !browser || !frame->IsMain()) return;
    std::string js;
    bool dark = true;
    bool is_main_browser = false;
    {
        std::lock_guard<std::mutex> lock(mu_);
        dark = dark_mode_;
        is_main_browser = browser_ && browser->IsSame(browser_);
        if (scena::policy::should_emit_main_nav(is_main_browser, true)) {
            js = BuildBridgeJS();
        }
    }
    ApplyColorScheme(browser, dark);
    if (is_main_browser) {
        EmitNavState(browser);
        ApplyChannelHints(browser, dark);
        frame->ExecuteJavaScript(js, frame->GetURL(), 0);
    }
}

void ScenaClient::OnLoadError(CefRefPtr<CefBrowser> browser,
                              CefRefPtr<CefFrame> frame,
                              ErrorCode errorCode,
                              const CefString& errorText,
                              const CefString& failedUrl) {
    if (!frame || !frame->IsMain() || errorCode == ERR_ABORTED || !emit_) return;
    bool is_main_browser = false;
    {
        std::lock_guard<std::mutex> lock(mu_);
        is_main_browser = browser_ && browser && browser->IsSame(browser_);
    }
    if (!is_main_browser) return;
    std::ostringstream oss;
    oss << "{\"type\":\"error\""
        << ",\"url\":\"" << scena::ipc::json_escape(failedUrl.ToString()) << "\""
        << ",\"error\":\"" << scena::ipc::json_escape(errorText.ToString()) << "\"}";
    emit_(oss.str());
}

bool ScenaClient::OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,
                                           CefRefPtr<CefFrame> /*frame*/,
                                           CefProcessId /*source_process*/,
                                           CefRefPtr<CefProcessMessage> message) {
    bool is_main_browser = false;
    {
        std::lock_guard<std::mutex> lock(mu_);
        is_main_browser = browser_ && browser && browser->IsSame(browser_);
    }
    if (!is_main_browser) return false;
    if (message->GetName() == "scenaMediaReport" && message->GetArgumentList()->GetSize() > 0 && emit_) {
        std::string raw = message->GetArgumentList()->GetString(0).ToString();
        std::ostringstream oss;
        oss << "{\"type\":\"media\""
            << ",\"url\":\"" << scena::ipc::json_escape(scena::ipc::extract_json_string(raw, "url")) << "\""
            << ",\"title\":\"" << scena::ipc::json_escape(scena::ipc::extract_json_string(raw, "title")) << "\""
            << ",\"subtitle\":\"" << scena::ipc::json_escape(scena::ipc::extract_json_string(raw, "subtitle")) << "\""
            << ",\"ogImageURL\":\"" << scena::ipc::json_escape(scena::ipc::extract_json_string(raw, "ogImageURL")) << "\""
            << ",\"artworkStrategy\":\"" << scena::ipc::json_escape(scena::ipc::extract_json_string(raw, "artworkStrategy")) << "\"}";
        emit_(oss.str());
        return true;
    }
    return false;
}

void ScenaClient::OnAfterCreated(CefRefPtr<CefBrowser> browser) {
    bool is_popup = false;
    bool closing = false;
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (shutting_down_) {
            closing = true;
        } else if (!browser_) {
            browser_ = browser;
        } else {
            popup_stack_.push(browser);
            is_popup = true;
        }
    }
    if (closing && browser) {
        browser->GetHost()->CloseBrowser(true);
        return;
    }
    if (is_popup && emit_) {
        std::string url = browser->GetMainFrame() ? browser->GetMainFrame()->GetURL().ToString() : "";
        std::ostringstream oss;
        oss << "{\"type\":\"popup_open\",\"url\":\"" << scena::ipc::json_escape(url) << "\"}";
        emit_(oss.str());
    }
}

void ScenaClient::OnBeforeClose(CefRefPtr<CefBrowser> browser) {
    bool should_quit = false;
    bool was_popup = false;
    bool popups_empty = false;
    CefRefPtr<CefBrowser> next_active;
    CefRefPtr<CefBrowser> main_ref;
    {
        std::lock_guard<std::mutex> lock(mu_);
        if (popup_stack_.remove_matching(browser, CefBrowserEq{})) {
            was_popup = true;
            popups_empty = popup_stack_.empty();
            next_active = popup_stack_.top(browser_);
            main_ref = browser_;
        } else if (browser_ && browser && browser->IsSame(browser_)) {
            browser_ = nullptr;
            should_quit = shutting_down_ && popup_stack_.empty();
        } else if (!browser_) {
            should_quit = shutting_down_ && popup_stack_.empty();
        }
    }
    if (was_popup) {
        if (popups_empty) {
            if (emit_) emit_("{\"type\":\"popup_closed\"}");
            if (main_ref) EmitNavState(main_ref);
        }
        if (next_active) {
            next_active->GetHost()->Invalidate(PET_VIEW);
        }
        return;
    }
    if (should_quit) {
        CefQuitMessageLoop();
    }
}

void ScenaClient::BeginShutdown() {
    std::vector<CefRefPtr<CefBrowser>> popups;
    {
        std::lock_guard<std::mutex> lock(mu_);
        shutting_down_ = true;
        popups = popup_stack_.drain();
    }
    for (auto& p : popups) {
        if (p) p->GetHost()->CloseBrowser(true);
    }
}

bool ScenaClient::OnBeforePopup(CefRefPtr<CefBrowser> browser,
                                CefRefPtr<CefFrame> /*frame*/,
                                int /*popup_id*/,
                                const CefString& target_url,
                                const CefString& /*target_frame_name*/,
                                CefLifeSpanHandler::WindowOpenDisposition /*target_disposition*/,
                                bool user_gesture,
                                const CefPopupFeatures& /*popupFeatures*/,
                                CefWindowInfo& windowInfo,
                                CefRefPtr<CefClient>& client,
                                CefBrowserSettings& settings,
                                CefRefPtr<CefDictionaryValue>& /*extra_info*/,
                                bool* no_javascript_access) {
    std::string url = target_url.ToString();
    bool allowed = false;
    bool is_auth_popup = false;
    {
        std::lock_guard<std::mutex> lock(mu_);
        allowed = IsHostAllowed(url, true);
        is_auth_popup = scena::policy::is_auth_popup_url(url, user_gesture, policy_.auth_hosts);
    }
    // Fail closed: is_auth_popup_url NEVER overrides a rejected allowlist decision.
    if (allowed && is_auth_popup) {
        windowInfo.SetAsWindowless(0);
        windowInfo.shared_texture_enabled = false;
        settings.windowless_frame_rate = 30;
        client = this;
        if (no_javascript_access) {
            *no_javascript_access = false;
        }
        return false;
    }
    if (allowed && browser && browser->GetMainFrame()) {
        browser->GetMainFrame()->LoadURL(url);
        return true;
    }
    if (emit_) {
        std::string host = scena::ipc::extract_host(url);
        std::ostringstream oss;
        oss << "{\"type\":\"blocked\",\"url\":\"" << scena::ipc::json_escape(url)
            << "\",\"blockedHost\":\"" << scena::ipc::json_escape(host)
            << "\",\"reason\":\"Popup host outside channel allowlist\"}";
        emit_(oss.str());
    }
    return true;
}

}  // namespace scena::cef
