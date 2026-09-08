#include "ClientApp.h"
#ifdef _WIN32
#include <SDL.h>
#endif
#include <OgreOverlaySystem.h>
#include <filesystem>
#include <iostream>
#include <thread>
#include <chrono>
#include <cstdlib>
namespace yonder {
struct NetClientTest { static size_t pending(const NetClient& client) { return client.commands_.size(); } };
}
static void require(bool value) { if(!value) throw std::runtime_error("Graphical recovery assertion failed"); }
// Production setup, frame loop, HUD, network handling and renderer. Only device
// configuration and settings location are isolated from the user's app state.
class RecoveryApp : public ClientApp {
    std::string plugins_;
public:
    RecoveryApp(uint16_t port,std::string plugins):ClientApp("127.0.0.1",port,"cpp_recovery","fixture",true),plugins_(std::move(plugins)) {}
    void createRoot() override {
        mRoot=OGRE_NEW Ogre::Root("","",(std::filesystem::temp_directory_path()/"yonder-graphical-recovery.log").string());
        mRoot->loadPlugin(plugins_+"/RenderSystem_GL3Plus");mRoot->loadPlugin(plugins_+"/Codec_STBI");
        mOverlaySystem=OGRE_NEW Ogre::OverlaySystem();
    }
    bool oneTimeConfig() override {
        auto* renderer=mRoot->getAvailableRenderers().front();mRoot->setRenderSystem(renderer);
        renderer->setConfigOption("Full Screen","No");renderer->setConfigOption("Video Mode","960 x 540");
        renderer->setConfigOption("VSync","No");return true;
    }
    void locateResources() override {
        auto& resources=Ogre::ResourceGroupManager::getSingleton();
        for(const auto& path:{std::string(OGRE_MEDIA_DIR "/Main"),std::string(OGRE_MEDIA_DIR "/RTShaderLib"),std::string(YONDER_ASSET_DIR)})
            resources.addResourceLocation(path,"FileSystem",Ogre::RGN_DEFAULT);
    }
};
struct ClientRecoveryCheck {
    static void wait(ClientApp& app,size_t count) {
        const auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(5);
        do {
            require(app.getRoot()->renderOneFrame());
            if(app.loggedIn_ && app.inventory_.size()==count && !yonder::NetClientTest::pending(app.net_) &&
                app.scn_->hasManualObject("terrain_0")) return;
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        } while(std::chrono::steady_clock::now()<deadline);
        require(false);
    }
    static void run(ClientApp& app) {
        wait(app,2);app.sendAction(6);require(yonder::NetClientTest::pending(app.net_)==1);
        std::cout<<"DROPPED"<<std::endl;
        std::string resume;std::getline(std::cin,resume);require(resume=="reconnect");
        app.net_.close();app.tryConnect();wait(app,1);
        for(int i=0;i<12;++i) require(app.getRoot()->renderOneFrame());
        app.getRenderWindow()->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-graphical-recovery.png").string());
        std::cout<<"PASS real C++ client PostgreSQL recovery with lost acknowledgement"<<std::endl;
        std::cout<<"PASS production graphical frame loop, terrain and inventory after reconnect"<<std::endl;
    }
};
int main(int argc,char** argv) {
    try {
        require(argc==2);RecoveryApp app(uint16_t(std::stoi(argv[1])),std::filesystem::absolute(argv[0]).parent_path().string());
        app.initApp();ClientRecoveryCheck::run(app);app.closeApp();return 0;
    } catch(const std::exception& error) {std::cerr<<error.what()<<std::endl;return 1;}
}
