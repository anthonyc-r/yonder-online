#include "ClientApp.h"
#include "TrailerScene.h"
#include <iostream>
#include <string>
#include <stdexcept>
#include <cstdlib>
#include <cmath>
int main(int argc, char **argv) {
    try {
        std::string host, user, pass, library, capture, previewFocus,avatarClip,avatarOutfit,avatarCaptures;
        float avatarTime=-1;
        float renderScale = 1.f;
        bool renderScaleOverride = false;
        uint16_t port = 0;
        bool connect = false, validation = false, demo = false, civicDemo = false, resize = false;
        uint32_t frames = 0;
        int preview = -1;
        int positional = 0;
        std::string trailerShot, trailerDirectory;
        unsigned trailerFps=30,trailerSeconds=12,trailerWidth=1920,trailerHeight=1080;
        bool trailerOptions=false;
        for (int i = 1; i < argc; ++i) {
            std::string arg = argv[i];
            auto value = [&] {
                if (++i >= argc)
                    throw std::runtime_error("Missing value for " + arg);
                return std::string(argv[i]);
            };
            auto bounded=[&](unsigned minimum,unsigned maximum) {
                auto text=value();size_t end=0;const auto n=std::stoul(text,&end);
                if(text.empty() || text[0]=='-' || end!=text.size() || n<minimum || n>maximum)
                    throw std::runtime_error("Invalid value for "+arg);
                return unsigned(n);
            };
            if(arg=="--trailer")trailerShot=value();
            else if(arg=="--capture-dir") {trailerDirectory=value();trailerOptions=true;}
            else if(arg=="--fps") {trailerFps=bounded(1,120);trailerOptions=true;}
            else if(arg=="--seconds") {trailerSeconds=bounded(1,120);trailerOptions=true;}
            else if(arg=="--width") {trailerWidth=bounded(320,7680);trailerOptions=true;}
            else if(arg=="--height") {trailerHeight=bounded(240,4320);trailerOptions=true;}
            else if (arg == "--validation")
                validation = true;
            else if (arg == "--render-scale") {
                const auto text = value();
                size_t end = 0;
                renderScale = std::stof(text, &end);
                if (end != text.size() || !std::isfinite(renderScale) || renderScale < .5f || renderScale > 1.f)
                    throw std::runtime_error("--render-scale requires a number from 0.5 to 1.0");
                renderScaleOverride = true;
            }
            else if (arg == "--avatar-outfit") avatarOutfit=value();
            else if (arg == "--avatar-captures") avatarCaptures=value();
            else if (arg == "--avatar-clip") avatarClip=value();
            else if (arg == "--avatar-time") avatarTime=std::stof(value());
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
                else if (name == "equipment") preview = 9;
                else if (name == "equipment-density") preview = 10;
                else if (name == "equipment-fit") preview = 11;
                else if (name == "goldsmithing") preview = 12;
                else if (name == "camp") preview = 13;
                else if (name == "traps") preview = 14;
                else if (name == "homestead") preview = 15;
                else if (name == "trail") preview = 16;
                else if (name == "hearths") preview = 17;
                else if (name == "rest") preview = 18;
                else if (name == "furniture") preview = 19;
                else if (name == "meals") preview = 20;
                else if (name == "garden-display") preview = 21;
                else if (name == "table-crafts") preview = 22;
                else if (name == "vases") preview = 23;
                else if (name == "garden-time") preview = 24;
                else if (name == "animals") preview = 25;
                else if (name == "item-piles") preview = 26;
                else if (name == "boundaries") preview = 4;
                else if (name == "vessels") preview = 5;
                else throw std::runtime_error("Unknown asset preview scene");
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
                             "path.bmp] [--resize-test] [--render-scale 0.5..1.0] [--demo] [--civic-demo] [--asset-preview mine|building|items|farming|boundaries|gardening|garden-density|garden|equipment|equipment-density|equipment-fit|goldsmithing|camp|traps|homestead|trail|hearths|rest|furniture|meals|garden-display|table-crafts|vases|garden-time|animals|item-piles] [--preview-focus [held:|offhand:|quarter:|side:|front:|back:]name] [--avatar-outfit family] [--avatar-clip name] [--avatar-time seconds] [--avatar-captures manifest] [--vulkan-library path]\n";
                std::cout<<"Offline trailer: --trailer forest-walk|wilderness|town-walk|harbour|sailing|distant-shore|coastal-camp\n"
                    <<"  --capture-dir EMPTY_DIRECTORY [--fps 30] [--seconds 12] [--width 1920] [--height 1080]\n"
                    <<"  Captures fixed-step, HUD-free BMP sequences; Escape cancels. Encode with client/scripts/render_trailer.py.\n"
                    <<"  coastal-camp uses the read-only world export in YONDER_LOCAL_MAP_PHOTO.\n";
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
        if(trailerOptions && trailerShot.empty())throw std::runtime_error("Trailer capture options require --trailer");
        if(!trailerShot.empty()) {
            if(!yonder::TrailerScene::validShot(trailerShot))throw std::runtime_error("Unknown trailer shot: "+trailerShot);
            if(trailerDirectory.empty())throw std::runtime_error("--trailer requires --capture-dir");
            if(positional || demo || preview>=0 || frames || resize || !capture.empty() || !avatarCaptures.empty() ||
               !previewFocus.empty() || !avatarClip.empty() || !avatarOutfit.empty() || avatarTime!=-1)
                throw std::runtime_error("--trailer cannot be combined with gameplay, preview or screenshot options");
        }
        if (!capture.empty() && !frames)
            throw std::runtime_error("Screenshot requires --frames N");
        if (!previewFocus.empty() && preview < 0)
            throw std::runtime_error("--preview-focus requires --asset-preview");
        if ((!avatarClip.empty() || !avatarOutfit.empty() || avatarTime!=-1) && preview!=9 && preview!=10 && preview!=11 &&
            !((preview>=18&&preview<=20) && avatarClip.empty() && avatarTime==-1))
            throw std::runtime_error("Avatar review options require an equipment preview scene");
        if (avatarTime!=-1 && avatarClip.empty())avatarClip="idle";
        if(!avatarCaptures.empty() && (frames || !capture.empty() || resize || (preview!=9 && preview!=10 && preview!=11)))
            throw std::runtime_error("--avatar-captures requires equipment preview and controls its own frames/screenshots");
        if (preview >= 0 && (positional || demo))
            throw std::runtime_error("Asset preview cannot be combined with a server connection or --demo");
        ClientApp app(host, port, user, pass, connect);
        app.init(validation, library,trailerShot.empty()?0:int(trailerWidth),trailerShot.empty()?0:int(trailerHeight));
        if (renderScaleOverride) app.setRenderScale(renderScale);
        if(!trailerShot.empty()) {
            app.renderTrailer(trailerShot,trailerDirectory,trailerFps,trailerFps*trailerSeconds);
            app.shutdown();return 0;
        }
        if (preview >= 0) app.assetPreview(preview, previewFocus,avatarClip,avatarTime,avatarOutfit);
        if(!avatarCaptures.empty())app.avatarCaptures(avatarCaptures);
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
