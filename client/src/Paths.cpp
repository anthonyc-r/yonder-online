#include "Paths.h"

#include <cstdint>
#include <fstream>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#elif defined(__APPLE__)
#include <mach-o/dyld.h>
#include <sys/syslimits.h>
#include <cstdlib>
#elif defined(__linux__)
#include <unistd.h>
#include <vector>
#endif

namespace yonder {
namespace {

bool fileReadable(const std::string& path) {
    std::ifstream f(path);
    return static_cast<bool>(f);
}

std::string executablePath() {
#ifdef _WIN32
    wchar_t wbuf[MAX_PATH];
    DWORD n = GetModuleFileNameW(nullptr, wbuf, MAX_PATH);
    if (n == 0 || n >= MAX_PATH)
        return {};
    int len = WideCharToMultiByte(CP_UTF8, 0, wbuf, int(n), nullptr, 0, nullptr, nullptr);
    if (len <= 0)
        return {};
    std::string out(size_t(len), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wbuf, int(n), out.data(), len, nullptr, nullptr);
    return out;
#elif defined(__APPLE__)
    char buf[PATH_MAX];
    uint32_t sz = sizeof(buf);
    if (_NSGetExecutablePath(buf, &sz) != 0)
        return {};
    char real[PATH_MAX];
    if (realpath(buf, real))
        return real;
    return buf;
#elif defined(__linux__)
    // /proc works independently of the working directory, argv[0], and symlinks.
    std::vector<char> buf(256);
    for (;;) {
        const auto n = readlink("/proc/self/exe", buf.data(), buf.size());
        if (n < 0) return {};
        if (static_cast<size_t>(n) < buf.size())
            return std::string(buf.data(), static_cast<size_t>(n));
        buf.resize(buf.size() * 2);
    }
#else
    return {};
#endif
}

std::string executableDir() {
    const std::string exe = executablePath();
    const auto slash = exe.find_last_of("/\\");
    if (slash == std::string::npos)
        return {};
    return exe.substr(0, slash);
}

} // namespace

std::string bundleResourceDir() {
#ifdef __APPLE__
    const std::string exe = executablePath();
    const std::string marker = ".app/Contents/MacOS";
    const auto pos = exe.find(marker);
    if (pos != std::string::npos)
        return exe.substr(0, pos + 4) + "/Contents/Resources";
#endif
    const std::string dir = executableDir();
    if (!dir.empty() && fileReadable(dir + "/assets/stick.png"))
        return dir;
    return {};
}

const std::string& assetDir() {
    static const std::string cached = [] {
        const std::string bundled = bundleResourceDir();
        if (!bundled.empty()) {
            const std::string dir = bundled + "/assets";
            if (fileReadable(dir + "/stick.png"))
                return dir;
        }
        return std::string(YONDER_ASSET_DIR);
    }();
    return cached;
}

bool bundledServer(std::string& host, uint16_t& port) {
    const std::string dir = bundleResourceDir();
    if (dir.empty())
        return false;
    std::ifstream f(dir + "/server.cfg");
    if (!f)
        return false;
    bool any = false;
    std::string key;
    while (f >> key) {
        if (key == "host") {
            std::string v;
            if (f >> v) {
                host = v;
                any = true;
            }
        } else if (key == "port") {
            int v = 0;
            if (f >> v && v > 0 && v < 65536) {
                port = uint16_t(v);
                any = true;
            }
        }
    }
    return any;
}

std::string iconFile() {
    const std::string bundled = bundleResourceDir();
    if (!bundled.empty()) {
        const std::string path = bundled + "/Yonder.png";
        if (fileReadable(path))
            return path;
    }
#ifdef YONDER_ICON_PATH
    if (fileReadable(YONDER_ICON_PATH))
        return YONDER_ICON_PATH;
#endif
    return {};
}

} // namespace yonder
