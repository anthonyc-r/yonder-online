#!/usr/bin/env bash
# Build dependencies for Ubuntu 24.04 (run as root, or with sudo).
set -euo pipefail
apt-get update
apt-get install -y --no-install-recommends \
    ripgrep build-essential cmake ninja-build git ca-certificates pkg-config patchelf \
    libsdl2-dev libvulkan-dev python3 glslang-tools spirv-tools vulkan-validationlayers mesa-vulkan-drivers \
    xvfb xauth
