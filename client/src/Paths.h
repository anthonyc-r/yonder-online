#pragma once

#include <cstdint>
#include <string>

namespace yonder {

// Game assets: packaged assets/ next to the exe (or Contents/Resources/assets
// in a .app), otherwise the compile-time source tree path.
const std::string& assetDir();

// Packaged resource dir: Contents/Resources inside a .app, the directory
// containing the exe when server.cfg sits beside it, or empty.
std::string bundleResourceDir();

// Default host/port from the packaged server.cfg. Returns false if missing.
bool bundledServer(std::string& host, uint16_t& port);

// App icon PNG: packaged resource dir, then the compile-time source file.
std::string iconFile();

} // namespace yonder
