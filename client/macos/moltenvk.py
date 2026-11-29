"""Locate the MoltenVK runtime and its license in SDK and Homebrew layouts."""
from pathlib import Path


def find_library(root, vulkan_library, env):
    explicit = env.get("YONDER_MOLTENVK_LIBRARY")
    if explicit:
        library = Path(explicit).expanduser()
        if library.is_file():
            return library.resolve()
        raise SystemExit(f"YONDER_MOLTENVK_LIBRARY is not a file: {library}")

    candidates = [root / "tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"]
    if env.get("VULKAN_SDK"):
        sdk = Path(env["VULKAN_SDK"]).expanduser()
        candidates += [sdk / "lib/libMoltenVK.dylib",
                       sdk.parent / "MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"]
    candidates += [Path(vulkan_library).parent / "libMoltenVK.dylib"]
    for prefix in (Path("/usr/local"), Path("/opt/homebrew")):
        candidates += [prefix / "lib/libMoltenVK.dylib",
                       prefix / "opt/molten-vk/lib/libMoltenVK.dylib"]
    for candidate in candidates:
        if candidate.is_file():
            return candidate.resolve()
    raise SystemExit("Cannot find libMoltenVK.dylib; set YONDER_MOLTENVK_LIBRARY to its full path")


def find_license(library, root):
    # Resolve Homebrew symlinks to find the formula's LICENSE. Iterate rather
    # than indexing parents: custom library paths can have any depth.
    candidates = [parent / "LICENSE" for parent in library.resolve().parents]
    candidates.append(root / "tools/vulkan/MoltenVK/LICENSE")
    return next((candidate for candidate in candidates if candidate.is_file()), None)
