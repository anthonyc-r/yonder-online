#include "ClientApp.h"
#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <SDL.h>
#include <windows.h>
#endif
#include <OgreException.h>
#include <cstdint>
#include <cstring>
#include <iostream>
#include <string>

namespace {

void showError(const std::string& msg) {
#ifdef _WIN32
    MessageBoxA(nullptr, msg.c_str(), "Yonder", MB_OK | MB_ICONERROR);
#else
    std::cerr << "yonder_client: " << msg << "\n";
#endif
}

} // namespace

int main(int argc, char** argv) {
    std::string host;
    uint16_t port = 0;
    std::string user;
    std::string pass;
    bool autoConnect = false;
    int a = 1;
    if (argc > 1 && std::strncmp(argv[1], "-psn_", 5) == 0)
        a = 2;
    if (argc > a) host = argv[a];
    if (argc > a + 1) port = uint16_t(std::stoi(argv[a + 1]));
    if (argc > a + 2) user = argv[a + 2];
    if (argc > a + 3) {
        pass = argv[a + 3];
        autoConnect = true;
    }

    try {
        ClientApp app(host, port, user, pass, autoConnect);
        app.initApp();
        app.getRoot()->startRendering();
        app.closeApp();
    } catch (const Ogre::Exception& e) {
        showError(e.getFullDescription());
        return 1;
    } catch (const std::exception& e) {
        showError(e.what());
        return 1;
    } catch (...) {
        showError("Unknown error");
        return 1;
    }
    return 0;
}
