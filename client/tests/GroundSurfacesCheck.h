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
        world.unloadChunk(0,0);
        require(world.surfaceTiles_.empty(),"Unloading retained surface overrides");
        std::cout<<"GROUND SURFACES replacement, crops, removal, flat geometry and streaming PASS\n";
    }
};
}
