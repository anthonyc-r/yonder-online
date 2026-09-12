#pragma once
#include <OgreTextureManager.h>
#include <cmath>

namespace yonder {
struct GroundSurfacesCheck {
    static void require(bool value,const char* message) {
        if(!value) throw std::runtime_error(message);
    }
    static void run(WorldView& world,Ogre::Root* root,Ogre::Camera*,Ogre::SceneNode* view,Ogre::RenderWindow* window) {
        ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.waterHeight=-20;
        world.applySnapshot(snapshot);
        ChunkData chunk;chunk.tileW=chunk.tileH=32;
        chunk.corners.assign(33*33,Corner{10,Material::Grass});
        // One level tile surrounded by varying heights exercises the blend seam.
        for(int y=0;y<=32;++y)for(int x=0;x<=32;++x)
            if(x<8||x>9||y<8||y>9)chunk.corners[y*33+x].height=10+(x+y)%7;
        world.applyChunk(chunk);
        for(int y=0;y<=8;++y)for(int x=0;x<=8;++x)
            require(std::abs(world.meshSurfaceY(8+x/8.f,8+y/8.f)-1.f)<1e-5f,"Equal corners rendered a bumpy tile");
        require(std::abs(world.meshSurfaceY(7.9999f,8.5f)-world.meshSurfaceY(8.0001f,8.5f))<.001f,"Flat terrain has an open boundary");
        GroundItem item;item.id=7000;item.tileX=10;item.tileY=10;
        auto indexCount=[&]() {
            size_t count=0;auto* mesh=world.chunkMeshes_.at(0);
            for(unsigned i=0;i<mesh->getNumSections();++i)
                count+=mesh->getSection(i)->getRenderOperation()->indexData->indexCount;
            return count;
        };
        const auto original=indexCount();
        const int types[]={90,92,93,94};
        for(int surface=0;surface<4;++surface) {
            item.type=ItemType(types[surface]);world.spawnItem(item);
            require(!world.items_.at(item.id).node,"Surface created an object mesh");
            require(world.surfaceTiles_.at((10u<<16)|10u)==surface,"Incorrect terrain surface mapping");
            require(indexCount()==original,"Surface duplicated or removed terrain triangles");
            auto texture=Ogre::TextureManager::getSingleton().getByName("YonderSurface"+std::to_string(surface)+"Tex");
            require(texture && texture->getWidth()==512 && texture->getHeight()==512,"Surface atlas cell was not extracted");
        }
        item.type=ItemType(97);world.spawnItem(item);
        require(world.items_.at(item.id).node && world.surfaceTiles_.at((10u<<16)|10u)==3,"Planting removed tilled soil or crop geometry");
        world.removeItem(item.id);
        require(world.surfaceTiles_.empty() && indexCount()==original,"Removing surface failed to restore terrain");
        for(int surface=0;surface<4;++surface)for(int y=0;y<3;++y)for(int x=0;x<3;++x) {
            GroundItem tile;tile.id=7100+surface*9+y*3+x;tile.type=ItemType(types[surface]);
            tile.tileX=5+surface*3+x;tile.tileY=12+y;world.spawnItem(tile);
        }
        Climate climate;climate.timeOfDayMs=climate.dayLengthMs/2;world.applyClimate(climate);
        view->setPosition(44,23,-29);view->lookAt(Ogre::Vector3(44,1,-54),Ogre::Node::TS_WORLD);
        for(int i=0;i<12;++i){world.tick(1.f/60);root->renderOneFrame();}
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-ground-surfaces.png").string());
        // Read the rendered surface, not just material defaults: climate must
        // darken every atlas surface, and a real candle must light it again.
        auto exposure=[&](int surface, bool night, float carried) {
            const float x=6.5f+surface*3.f, y=13.5f;
            const float ground=world.meshSurfaceY(x,y);
            view->setPosition(x*4,ground+7.f,-y*4);
            view->lookAt(Ogre::Vector3(x*4,ground,-y*4-.01f),Ogre::Node::TS_WORLD);
            climate.timeOfDayMs=night?0:climate.dayLengthMs/2;
            world.applyClimate(climate);
            world.updateLighting(x,y,ground,carried,0);
            for(int i=0;i<4;++i){world.tick(1.f/60);root->renderOneFrame();}
            const auto filename="yonder-surface-"+std::to_string(surface)+(night?(carried?"-candle.png":"-night.png"):"-day.png");
            window->writeContentsToFile((std::filesystem::temp_directory_path()/filename).string());
            const unsigned w=window->getWidth(),h=window->getHeight();
            std::vector<uint8_t> pixels(size_t(w)*h*4);
            window->copyContentsToMemory(Ogre::Box(0,0,w,h),Ogre::PixelBox(w,h,1,Ogre::PF_BYTE_RGBA,pixels.data()),Ogre::RenderTarget::FB_FRONT);
            double sum=0;unsigned count=0;
            for(unsigned py=h*3/8;py<h*5/8;++py)for(unsigned px=w*3/8;px<w*5/8;++px) {
                const auto i=(size_t(py)*w+px)*4;
                sum+=(pixels[i]+pixels[i+1]+pixels[i+2])/765.0;++count;
            }
            return sum/count;
        };
        for(int surface=0;surface<4;++surface) {
            const auto day=exposure(surface,false,0);
            const auto night=exposure(surface,true,0);
            const auto candle=exposure(surface,true,3600);
            std::cout<<"SURFACE "<<types[surface]<<" day="<<day<<" night="<<night<<" candle="<<candle<<"\n";
            require(day>.02 && night<day*.15,"Ground surface retained daylight shading at night");
            require(candle>night+.01,"Ground surface did not receive candle light");
        }
        // These materials must also track non-sky climate state. Values are
        // deliberately distinct from shader defaults to detect omissions.
        const Ogre::Vector4 fogColour(.12f,.16f,.20f,1.f);
        world.setFogParams(Ogre::ColourValue(.12f,.16f,.20f),.012f,.7f);
        world.setShadowStrength(.35f);
        for(int surface=0;surface<4;++surface) {
            auto material=Ogre::MaterialManager::getSingleton().getByName("YonderSurface"+std::to_string(surface));
            auto params=material->getTechnique(0)->getPass(0)->getFragmentProgramParameters();
            for(const auto& entry:std::vector<std::pair<const char*,float>>{{"fogColour",fogColour.x},{"fogParams",.012f},{"shadowStrength",.35f}}) {
                const auto* def=params->_findNamedConstantDefinition(entry.first,false);
                require(def && std::abs(*params->getFloatPointer(def->physicalIndex)-entry.second)<1e-6f,
                    "Ground surface missed a climate parameter update");
            }
        }
        world.unloadChunk(0,0);
        require(world.surfaceTiles_.empty(),"Unloading retained surface overrides");
        std::cout<<"GROUND SURFACES replacement, crops, removal, flat geometry and streaming PASS\n";
    }
};
}
