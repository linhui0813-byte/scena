#include "scena_app.hpp"

#include <utility>

namespace scena::cef {

ScenaV8Handler::ScenaV8Handler(CefRefPtr<CefBrowser> browser)
    : browser_(std::move(browser)) {}

bool ScenaV8Handler::Execute(const CefString& name,
                             CefRefPtr<CefV8Value> /*object*/,
                             const CefV8ValueList& arguments,
                             CefRefPtr<CefV8Value>& retval,
                             CefString& /*exception*/) {
    if (name == "scenaMediaReport" && !arguments.empty() && arguments[0]->IsString() && browser_) {
        auto msg = CefProcessMessage::Create("scenaMediaReport");
        msg->GetArgumentList()->SetString(0, arguments[0]->GetStringValue());
        browser_->GetMainFrame()->SendProcessMessage(PID_BROWSER, msg);
        retval = CefV8Value::CreateBool(true);
        return true;
    }
    return false;
}

ScenaApp::ScenaApp(std::string widevine_dir, bool dark_mode)
    : widevine_dir_(std::move(widevine_dir)),
      dark_mode_(dark_mode) {}

void ScenaApp::OnBeforeCommandLineProcessing(const CefString& /*process_type*/,
                                             CefRefPtr<CefCommandLine> command_line) {
    // Enable Wayland/headless-friendly OSR rendering without requiring X11 parent windows.
    command_line->AppendSwitchWithValue("ozone-platform", "headless");
    command_line->AppendSwitch("disable-gpu-compositing");
    command_line->AppendSwitch("use-gl=angle");
    command_line->AppendSwitch("use-angle=swiftshader-webgl");
    command_line->AppendSwitch("enable-unsafe-swiftshader");
    command_line->AppendSwitch("no-sandbox");
    command_line->AppendSwitch("disable-dev-shm-usage");
    command_line->AppendSwitchWithValue("autoplay-policy", "no-user-gesture-required");
    if (dark_mode_) {
        command_line->AppendSwitch("force-dark-mode");
        command_line->AppendSwitchWithValue("blink-settings", "preferredColorScheme=0");
    } else {
        command_line->AppendSwitchWithValue("blink-settings", "preferredColorScheme=1");
    }
    // Only pass user-discovered runtime Widevine CDM path (NEVER bundled).
    if (!widevine_dir_.empty()) {
        command_line->AppendSwitchWithValue("widevine-cdm-path", widevine_dir_);
    }
}

void ScenaApp::OnContextCreated(CefRefPtr<CefBrowser> browser,
                                CefRefPtr<CefFrame> frame,
                                CefRefPtr<CefV8Context> context) {
    if (!frame || !frame->IsMain()) return;
    CefRefPtr<CefV8Value> global = context->GetGlobal();
    CefRefPtr<CefV8Handler> handler = new ScenaV8Handler(browser);
    CefRefPtr<CefV8Value> fn = CefV8Value::CreateFunction("scenaMediaReport", handler);
    global->SetValue("scenaMediaReport", fn, V8_PROPERTY_ATTRIBUTE_READONLY);
}

}  // namespace scena::cef
