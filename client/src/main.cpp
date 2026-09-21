#include "ClientApp.h"
#include <iostream>
#include <string>
#include <stdexcept>
#include <cstdlib>
int main(int argc, char **argv) {
    try {
        std::string host, user, pass, library, capture, previewFocus;
        uint16_t port = 0;
        bool connect = false, validation = false, demo = false, civicDemo = false, resize = false;
        uint32_t frames = 0;
        int preview = -1;
        int positional = 0;
        for (int i = 1; i < argc; ++i) {
            std::string arg = argv[i];
            auto value = [&] {
                if (++i >= argc)
                    throw std::runtime_error("Missing value for " + arg);
                return std::string(argv[i]);
            };
            if (arg == "--validation")
                validation = true;
            else if (arg == "--preview-focus")
                previewFocus = value();
            else if (arg == "--asset-preview") {
                auto name = value();
                if (name == "mine") preview = 0;
                else if (name == "building") preview = 1;
                else if (name == "items") preview = 2;
                else if (name == "farming") preview = 3;
                else if (name == "gardening") preview = 6;
                else if (name == "garden-density") preview = 7;
                else if (name == "garden") preview = 8;
                else if (name == "boundaries") preview = 4;
                else if (name == "vessels") preview = 5;
                else throw std::runtime_error("Preview scene must be mine, building, items, farming or boundaries");
            }
            else if (arg == "--civic-demo") { demo = true; civicDemo = true; }
            else if (arg == "--demo")
                demo = true;
            else if (arg == "--resize-test")
                resize = true;
            else if (arg == "--vulkan-library")
                library = value();
            else if (arg == "--screenshot")
                capture = value();
            else if (arg == "--smoke-test")
                frames = 5;
            else if (arg == "--frames") {
                auto text = value();
                size_t end = 0;
                auto n = std::stoul(text, &end);
                if (end != text.size() || n > 10000000)
                    throw std::runtime_error("Invalid frame limit");
                frames = uint32_t(n);
            } else if (arg == "--help") {
                std::cout << "Yonder Vulkan client [host port user password] [--validation] [--frames N] [--screenshot "
                             "path.bmp] [--resize-test] [--demo] [--civic-demo] [--asset-preview mine|building|items|farming|boundaries|gardening|garden-density] [--preview-focus name] [--vulkan-library path]\n";
                return 0;
            } else if (arg.rfind("-psn_", 0) == 0)
                continue;
            else if (arg.rfind("--", 0) == 0)
                throw std::runtime_error("Unknown option: " + arg);
            else {
                switch (positional++) {
                case 0:
                    host = arg;
                    break;
                case 1: {
                    size_t end = 0;
                    auto p = std::stoul(arg, &end);
                    if (end != arg.size() || p < 1 || p > 65535)
                        throw std::runtime_error("Invalid port");
                    port = uint16_t(p);
                    break;
                }
                case 2:
                    user = arg;
                    break;
                case 3:
                    pass = arg;
                    connect = true;
                    break;
                default:
                    throw std::runtime_error("Too many positional arguments");
                }
            }
        }
        if (!capture.empty() && !frames)
            throw std::runtime_error("Screenshot requires --frames N");
        if (!previewFocus.empty() && preview < 0)
            throw std::runtime_error("--preview-focus requires --asset-preview");
        if (preview >= 0 && (positional || demo))
            throw std::runtime_error("Asset preview cannot be combined with a server connection or --demo");
        ClientApp app(host, port, user, pass, connect);
        app.init(validation, library);
        if (preview >= 0) app.assetPreview(preview, previewFocus);
        if (demo)
            app.demo(civicDemo);
        app.run(frames, capture, resize);
        unsigned errors = app.validationErrors();
        app.shutdown();
        return errors ? 2 : 0;
    } catch (const std::exception &e) {
        std::cerr << "Yonder: " << e.what() << '\n';
        return 1;
    }
}
