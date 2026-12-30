#pragma once

#include <algorithm>
#include <arpa/inet.h>
#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <unistd.h>
#include <vector>

namespace scena::ipc {

constexpr uint32_t kMaxFrameBytes = 4u * 1024u * 1024u;

inline bool write_exact(int fd, const void* buf, size_t len) {
    const auto* ptr = static_cast<const uint8_t*>(buf);
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = ::write(fd, ptr + sent, len - sent);
        if (n <= 0) return false;
        sent += static_cast<size_t>(n);
    }
    return true;
}

inline bool read_exact(int fd, void* buf, size_t len) {
    auto* ptr = static_cast<uint8_t*>(buf);
    size_t got = 0;
    while (got < len) {
        ssize_t n = ::read(fd, ptr + got, len - got);
        if (n <= 0) return false;
        got += static_cast<size_t>(n);
    }
    return true;
}

inline bool encode_frame(const std::string& json_payload, std::vector<uint8_t>& out) {
    if (json_payload.empty() || json_payload.size() > kMaxFrameBytes) {
        return false;
    }
    uint32_t be_len = htonl(static_cast<uint32_t>(json_payload.size()));
    out.resize(4 + json_payload.size());
    auto* hdr = reinterpret_cast<const uint8_t*>(&be_len);
    std::copy(hdr, hdr + 4, out.begin());
    std::copy(json_payload.begin(), json_payload.end(), out.begin() + 4);
    return true;
}

inline bool decode_frame_header(const uint8_t hdr[4], uint32_t& out_len) {
    uint32_t be_len = 0;
    std::copy(hdr, hdr + 4, reinterpret_cast<uint8_t*>(&be_len));
    uint32_t len = ntohl(be_len);
    if (len == 0 || len > kMaxFrameBytes) {
        return false;
    }
    out_len = len;
    return true;
}

inline bool write_frame(int fd, const std::string& json_payload) {
    std::vector<uint8_t> frame;
    if (!encode_frame(json_payload, frame)) {
        return false;
    }
    return write_exact(fd, frame.data(), frame.size());
}

inline bool read_frame(int fd, std::string& out_json) {
    uint8_t hdr[4];
    if (!read_exact(fd, hdr, 4)) {
        return false;
    }
    uint32_t len = 0;
    if (!decode_frame_header(hdr, len)) {
        return false;
    }
    out_json.resize(len);
    return read_exact(fd, out_json.data(), len);
}

inline std::string json_escape(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[7];
                    snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    return out;
}

inline void append_utf8(std::string& out, uint32_t cp) {
    if (cp <= 0x7Fu) {
        out.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FFu) {
        out.push_back(static_cast<char>(0xC0u | (cp >> 6)));
        out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
    } else if (cp <= 0xFFFFu) {
        out.push_back(static_cast<char>(0xE0u | (cp >> 12)));
        out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
        out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
    } else if (cp <= 0x10FFFFu) {
        out.push_back(static_cast<char>(0xF0u | (cp >> 18)));
        out.push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
        out.push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
        out.push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
    }
}

inline bool parse_hex4(const std::string& s, size_t pos, uint32_t& val) {
    if (pos + 4 > s.size()) return false;
    val = 0;
    for (size_t i = 0; i < 4; ++i) {
        char c = s[pos + i];
        uint32_t d = 0;
        if (c >= '0' && c <= '9') d = static_cast<uint32_t>(c - '0');
        else if (c >= 'a' && c <= 'f') d = static_cast<uint32_t>(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') d = static_cast<uint32_t>(c - 'A' + 10);
        else return false;
        val = (val << 4) | d;
    }
    return true;
}

inline std::string decode_json_string_at(const std::string& json, size_t& pos) {
    std::string out;
    while (pos < json.size()) {
        char c = json[pos++];
        if (c == '\\' && pos < json.size()) {
            char next = json[pos++];
            switch (next) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case '/': out.push_back('/'); break;
                case 'b': out.push_back('\b'); break;
                case 'f': out.push_back('\f'); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                case 'u': {
                    uint32_t u1 = 0;
                    if (parse_hex4(json, pos, u1)) {
                        pos += 4;
                        if (u1 >= 0xD800u && u1 <= 0xDBFFu &&
                            pos + 6 <= json.size() && json[pos] == '\\' && json[pos + 1] == 'u') {
                            uint32_t u2 = 0;
                            if (parse_hex4(json, pos + 2, u2) && u2 >= 0xDC00u && u2 <= 0xDFFFu) {
                                pos += 6;
                                uint32_t cp = 0x10000u + (((u1 - 0xD800u) << 10) | (u2 - 0xDC00u));
                                append_utf8(out, cp);
                                break;
                            }
                        }
                        append_utf8(out, u1);
                    }
                    break;
                }
                default: out.push_back(next); break;
            }
        } else if (c == '"') {
            break;
        } else {
            out.push_back(c);
        }
    }
    return out;
}

inline std::string extract_json_string(const std::string& json, const std::string& key) {
    std::string needle = "\"" + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return {};
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return {};
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\n' || json[pos] == '\r')) ++pos;
    if (pos >= json.size() || json[pos] != '"') return {};
    ++pos;
    return decode_json_string_at(json, pos);
}

inline int extract_json_int(const std::string& json, const std::string& key, int fallback = 0) {
    std::string needle = "\"" + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return fallback;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return fallback;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
    if (pos >= json.size()) return fallback;
    char* end = nullptr;
    long v = std::strtol(json.c_str() + pos, &end, 10);
    if (end == json.c_str() + pos) return fallback;
    return static_cast<int>(v);
}

inline double extract_json_double(const std::string& json, const std::string& key, double fallback = 0.0) {
    std::string needle = "\"" + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return fallback;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return fallback;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\n' || json[pos] == '\r')) ++pos;
    if (pos >= json.size()) return fallback;
    char* end = nullptr;
    double v = std::strtod(json.c_str() + pos, &end);
    if (end == json.c_str() + pos) return fallback;
    return v;
}

inline bool has_json_bool(const std::string& json, const std::string& key, bool& out) {
    std::string needle = "\"" + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return false;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return false;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\n' || json[pos] == '\r')) ++pos;
    if (json.compare(pos, 4, "true") == 0) {
        out = true;
        return true;
    }
    if (json.compare(pos, 5, "false") == 0) {
        out = false;
        return true;
    }
    return false;
}

inline bool extract_json_bool(const std::string& json, const std::string& key, bool fallback = false) {
    bool v = fallback;
    return has_json_bool(json, key, v) ? v : fallback;
}

inline std::vector<std::string> extract_json_string_array(const std::string& json, const std::string& key) {
    std::vector<std::string> out;
    std::string needle = "\"" + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return out;
    pos = json.find('[', pos + needle.size());
    if (pos == std::string::npos) return out;
    ++pos;
    while (pos < json.size()) {
        while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\n' || json[pos] == '\r' || json[pos] == ',')) ++pos;
        if (pos >= json.size() || json[pos] == ']') break;
        if (json[pos] != '"') break;
        ++pos;
        out.push_back(decode_json_string_at(json, pos));
    }
    return out;
}

inline std::string to_lower_ascii(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) {
        return static_cast<char>(std::tolower(c));
    });
    return s;
}

// Extracts the normalized host from a URL authority, stripping userinfo up to the last '@'
// and handling IPv6 bracketed literals so https://allowed.com:x@evil.com/ yields "evil.com".
inline std::string extract_host(const std::string& url) {
    auto scheme_end = url.find("://");
    if (scheme_end == std::string::npos) return {};
    auto auth_start = scheme_end + 3;
    auto auth_end = url.find_first_of("/?#\\", auth_start);
    if (auth_end == std::string::npos) auth_end = url.size();
    std::string authority = url.substr(auth_start, auth_end - auth_start);
    if (auto at = authority.rfind('@'); at != std::string::npos) {
        authority = authority.substr(at + 1);
    }
    if (authority.empty()) return {};
    if (authority.front() == '[') {
        auto close = authority.find(']');
        if (close == std::string::npos) return {};
        return to_lower_ascii(authority.substr(1, close - 1));
    }
    if (auto colon = authority.find(':'); colon != std::string::npos) {
        authority = authority.substr(0, colon);
    }
    return to_lower_ascii(authority);
}

inline bool host_matches(const std::string& host, const std::string& pattern) {
    std::string h = to_lower_ascii(host);
    std::string p = to_lower_ascii(pattern);
    if (h.empty() || p.empty()) return false;
    if (h == p) return true;
    return h.size() > p.size() + 1 &&
           h[h.size() - p.size() - 1] == '.' &&
           h.compare(h.size() - p.size(), p.size(), p) == 0;
}

}  // namespace scena::ipc
