#pragma once

#include <cstdint>
#include <string>

namespace yonder {

// Game assets: packaged assets/ next to the exe (or Contents/Resources/assets
// in a .app), otherwise the compile-time source tree path.
const std::string& assetDir();

// Packaged resource dir: Contents/Resources inside a .app, the directory
// containing the exe when packaged assets sit beside it, or empty.
std::string bundleResourceDir();

// Optional host/port from a local server.cfg (not shipped). Returns false if missing.
bool bundledServer(std::string& host, uint16_t& port);

// App icon PNG: packaged resource dir, then the compile-time source file.
std::string iconFile();

} // namespace yonder
