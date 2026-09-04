#pragma once

#include <cstdint>
#include <string>

namespace yonder {

// Game assets: bundle Resources/assets when packaged, otherwise the compile-time
// source tree path.
const std::string& assetDir();

// Contents/Resources inside a .app, or empty when not running from a bundle.
std::string bundleResourceDir();

// Default host/port from Contents/Resources/server.cfg. Returns false if missing.
bool bundledServer(std::string& host, uint16_t& port);

// App icon PNG: bundle Resources, then the compile-time source file.
std::string iconFile();

} // namespace yonder
