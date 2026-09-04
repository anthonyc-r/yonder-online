#pragma once

#ifdef __APPLE__

namespace yonder {

void applyAppIcon();

} // namespace yonder

#else

namespace yonder {

inline void applyAppIcon() {}

} // namespace yonder

#endif
