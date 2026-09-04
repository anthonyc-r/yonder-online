#include "ClientApp.h"
#ifdef _WIN32
#include <SDL.h>
#endif
#include <cstdint>
#include <cstring>
#include <iostream>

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
    } catch (const std::exception& e) {
        std::cerr << "yonder_client: " << e.what() << "\n";
        return 1;
    }
    return 0;
}
