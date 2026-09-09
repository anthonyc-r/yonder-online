#pragma once
#include <chrono>

namespace yonder {
struct LightSourcesCheck {
    static void require(bool ok,const char* message) { if(!ok)throw std::runtime_error(message); }
    static void run(WorldView& world,Ogre::Root* root,Ogre::Camera*,Ogre::SceneNode* view,Ogre::RenderWindow* window) {
        ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.waterHeight=-20;
        world.applySnapshot(snapshot);
        ChunkData chunk;chunk.tileW=chunk.tileH=32;
        chunk.corners.assign(33*33,Corner{10,Material::Grass});world.applyChunk(chunk);
        Climate climate;climate.timeOfDayMs=0;world.applyClimate(climate);
        view->setPosition(42,2.65f,-42);view->lookAt(Ogre::Vector3(42,1,-51),Ogre::Node::TS_WORLD);
        auto exposure=[&](float carried,const char* filename) {
            world.updateLighting(10.5f,10.5f,1.f,carried,0);
            for(int i=0;i<8;++i){world.tick(1.f/60);root->renderOneFrame();}
            window->writeContentsToFile((std::filesystem::temp_directory_path()/filename).string());
            const unsigned w=window->getWidth(),h=window->getHeight();
            std::vector<uint8_t> pixels(size_t(w)*h*4);
            window->copyContentsToMemory(Ogre::Box(0,0,w,h),Ogre::PixelBox(w,h,1,Ogre::PF_BYTE_RGBA,pixels.data()),Ogre::RenderTarget::FB_FRONT);
            double sum=0;unsigned count=0;
            for(unsigned y=h/2;y<h*7/8;++y)for(unsigned x=w/4;x<w*3/4;++x) {
                const auto i=(size_t(y)*w+x)*4;sum+=(pixels[i]+pixels[i+1]+pixels[i+2])/765.0;++count;
            }
            return sum/count;
        };
        auto count=[&]() {
            const auto& def=world.localLightParams_->getConstantDefinition("localLightCount");
            return *world.localLightParams_->getFloatPointer(def.physicalIndex);
        };
        const double dark=exposure(0,"yonder-light-night-dark.png");
        const double carried=exposure(3600,"yonder-light-night-carried.png");
        require(carried>dark+.02,"Carried candle did not light outdoor ground");
        world.setHeldItem(ItemType(133),true);
        exposure(3600,"yonder-light-night-held.png");
        const auto& pd=world.localLightParams_->getConstantDefinition("localLightPosition");
        Ogre::Vector3 before(world.localLightParams_->getFloatPointer(pd.physicalIndex));
        view->setPosition(46,2.65f,-42);world.updateLighting(11.5f,10.5f,1.f,3600,0);
        Ogre::Vector3 after(world.localLightParams_->getFloatPointer(pd.physicalIndex));
        require(std::abs(after.x-before.x-4.f)<.001f,"Held flame did not follow the camera");
        view->setPosition(42,2.65f,-42);world.setHeldItem(ItemType(133),false);
        GroundItem candle;candle.id=1000;candle.type=ItemType(133);candle.tileX=10;candle.tileY=11;candle.lightSeconds=3600;
        world.spawnItem(candle);
        const double placed=exposure(0,"yonder-light-night-placed.png");
        const double both=exposure(3600,"yonder-light-night-overlap.png");
        require(placed>dark+.005 && both>std::max(carried,placed)+.003,"Placed/overlapping lights failed");
        candle.lightSeconds=.1f;world.spawnItem(candle);world.updateLighting(10.5f,10.5f,1,0,.2f);
        require(count()==0 && world.lightFlames_->getNumBillboards()==0,"Burnt-out light or flame persisted outdoors");
        const double expired=exposure(0,"yonder-light-night-expired.png");
        require(std::abs(expired-dark)<.003,"Burnout left residual illumination");
        world.removeItem(candle.id);
        GroundItem fire=candle;fire.id=2000;fire.type=ItemType(136);fire.tileX=11;fire.lightSeconds=3600;
        RenderPart part;part.type=136;fire.renderParts.push_back(part);
        world.spawnItem(fire);
        const double campfire=exposure(0,"yonder-light-night-campfire.png");
        require(campfire>dark+.02,"Campfire did not illuminate outdoors");
        world.removeItem(fire.id);fire.type=ItemType(137);fire.renderParts[0].type=137;world.spawnItem(fire);
        const double furnace=exposure(0,"yonder-light-night-furnace.png");
        require(furnace>dark+.01,"Furnace did not illuminate outdoors");
        world.removeItem(fire.id);
        // A crowded scene cannot increase the shader budget. Time exactly the
        // same geometry with zero/eight lights after warming each case.
        for(unsigned i=0;i<24;++i){candle.id=3000+i;candle.tileX=9+i%4;candle.tileY=11+i/4;candle.lightSeconds=3600;world.spawnItem(candle);}
        world.updateLighting(10.5f,10.5f,1,3600,0);
        require(count()==kLocalLightCapacity,"Nearby light budget is not bounded");
        require(std::abs(world.localLightParams_->getFloatPointer(pd.physicalIndex)[0]-42.f)<.001f &&
            std::abs(world.localLightParams_->getFloatPointer(pd.physicalIndex)[1]-2.25f)<.001f,"Carried light lost priority");
        auto timing=[&](bool lit) {
            for(auto& kv:world.items_)kv.second.def.lightSeconds=lit?3600:0;
            std::vector<double> frames,updates;
            for(int i=-20;i<80;++i) {
                const auto start=std::chrono::steady_clock::now();
                world.updateLighting(10.5f,10.5f,1,lit?3600:0,1.f/60);
                const auto updated=std::chrono::steady_clock::now();
                root->renderOneFrame();
                const auto end=std::chrono::steady_clock::now();
                if(i>=0){updates.push_back(std::chrono::duration<double,std::milli>(updated-start).count());frames.push_back(std::chrono::duration<double,std::milli>(end-start).count());}
            }
            std::sort(frames.begin(),frames.end());std::sort(updates.begin(),updates.end());
            std::cout<<"LOCAL LIGHTS budget="<<(lit?8:0)<<" update_p50_ms="<<updates[40]<<" frame_p50_ms="<<frames[40]<<" frame_p95_ms="<<frames[76]<<"\n";
        };
        timing(false);timing(true);
        world.applySnapshot(snapshot);require(count()==0,"Snapshot retained old light sources");
        std::cout<<"LOCAL LIGHTS dark="<<dark<<" carried="<<carried<<" placed="<<placed<<" overlap="<<both<<" campfire="<<campfire<<" furnace="<<furnace<<" PASS\n";
    }
};
}
