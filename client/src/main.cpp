#include "ClientApp.h"
#include <iostream>

int main(int argc, char** argv) {
    std::string host = "127.0.0.1";
    uint16_t port = 4000;
    std::string user = "alice";
    std::string pass = "alice";
    if (argc > 1) host = argv[1];
    if (argc > 2) port = uint16_t(std::stoi(argv[2]));
    if (argc > 3) user = argv[3];
    if (argc > 4) pass = argv[4];

    try {
        ClientApp app(host, port, user, pass);
        app.initApp();
        app.getRoot()->startRendering();
        app.closeApp();
    } catch (const std::exception& e) {
        std::cerr << "yonder_client: " << e.what() << "\n";
        return 1;
    }
    return 0;
}
