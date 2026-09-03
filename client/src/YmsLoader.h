#pragma once

#include <Ogre.h>
#include <string>

namespace yonder {

// Load a YMS mesh (converted glTF) into MeshManager under meshName.
// Returns false if the file is missing or corrupt; the caller then falls back
// to the old primitive boxes.
bool loadYmsMesh(const std::string& resourceName, const std::string& meshName);

} // namespace yonder
