#!/usr/bin/env bash
# Build dependencies for Ubuntu 24.04 (run as root, or with sudo).
set -euo pipefail
apt-get update
apt-get install -y --no-install-recommends \
    ripgrep build-essential cmake ninja-build git ca-certificates pkg-config patchelf \
    libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxi-dev libxinerama-dev \
    libxss-dev libxxf86vm-dev libxkbcommon-dev libwayland-dev wayland-protocols \
    libgl1-mesa-dev libegl1-mesa-dev libasound2-dev libpulse-dev libudev-dev \
    libsdl2-dev libvulkan-dev glslang-tools vulkan-validationlayers mesa-vulkan-drivers \
    xvfb xauth libgl1-mesa-dri mesa-utils
