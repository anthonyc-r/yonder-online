#pragma once
#include "ImportedModels.h"
#include <OgreSubEntity.h>
#include <OgreMeshManager.h>
#include <cmath>

namespace yonder {
struct ImportedModelsCheck {
    static void require(bool value, const char* message) {
        if (!value) throw std::runtime_error(message);
    }
    static void buildingPlans(WorldView& world, Ogre::Root* root, Ogre::SceneNode* view,
                              Ogre::RenderWindow* window) {
        GroundItem plan; plan.id=2500; plan.type=ItemType(88); plan.tileX=plan.tileY=4;
        const std::vector<std::vector<std::pair<int,int>>> layouts={
            {}, {{0,0}}, {{0,0},{1,0}}, {{0,0},{1,0},{0,1}},
            {{0,0},{1,0},{0,1},{1,1}},
            {{0,0},{1,0},{2,0},{0,1},{2,1},{0,2},{1,2},{2,2}}
        };
        const int edges[]={4,4,6,8,8,16};
        const auto* source=world.importedModel(88);
        for (size_t layout=0; layout<layouts.size(); ++layout) {
            plan.renderParts.clear();
            for (auto [x,y]:layouts[layout]) {
                RenderPart part; part.type=88; part.x=x*4; part.z=y*4;
                part.y=.02f; part.r=.3f; part.g=part.b=.8f;
                plan.renderParts.push_back(part);
            }
            world.spawnItem(plan);
            auto& instance=world.items_.at(plan.id);
            auto* entity=static_cast<Ogre::Entity*>(instance.node->getAttachedObject(0));
            require(entity->getNumSubEntities()==edges[layout],"Plan has missing or shared interior borders");
            std::vector<Ogre::Vector3> points; const std::vector<uint32_t>* indices=nullptr;
            require(world.itemWorldMesh(instance,points,indices) && indices &&
                    indices->size()==source->cpu.indices.size()*edges[layout],"Plan border lost picking triangles");
            const auto heights=std::minmax_element(points.begin(),points.end(),[](const auto& a,const auto& b){return a.y<b.y;});
            const float height=heights.second->y-heights.first->y;
            require(height>1.8f && height<1.9f,"Plan border lost its upright proportions");
            const auto hit=world.pick(Ogre::Ray({18,5,-18},{0,-1,0}),4,4);
            require(hit.kind!=WorldPick::Kind::Item || hit.id!=plan.id,"Plan still fills the tile centre");
            const auto centre=(points[(*indices)[0]]+points[(*indices)[1]]+points[(*indices)[2]])/3;
            auto normal=(points[(*indices)[1]]-points[(*indices)[0]]).crossProduct(points[(*indices)[2]]-points[(*indices)[0]]).normalisedCopy();
            const auto borderHit=world.pick(Ogre::Ray(centre+normal*.1f,-normal),centre.x/4,-centre.z/4);
            require(borderHit.kind==WorldPick::Kind::Item && borderHit.id==plan.id,"Upright border cannot be picked");
            if (layout==3) {
                view->setOrientation(Ogre::Quaternion::IDENTITY); view->setPosition(31,11,-7);
                view->lookAt(Ogre::Vector3(20,.8f,-20),Ogre::Node::TS_WORLD);
                for (int frame=0;frame<3;++frame) {world.tick(1.f/60);root->renderOneFrame();}
                window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-models-plan.png").string());
            }
            world.removeItem(plan.id);
            require(!Ogre::MeshManager::getSingleton().resourceExists("yonder_expansion_2500"),"Plan border mesh leaked");
        }
        std::cout<<"PLAN upright borders, single tiles, shared edges, concave footprints, courtyard, picking and cleanup PASS\n";
    }
    static void droppedTools(WorldView& world, Ogre::Root* root, Ogre::Camera* camera,
                             Ogre::SceneNode* view, Ogre::RenderWindow* window) {
        for (int surface=0; surface<3; ++surface) {
            ChunkData chunk; chunk.tileW=chunk.tileH=32;
            for (int y=0; y<=32; ++y) for (int x=0; x<=32; ++x)
                chunk.corners.push_back(Corner{surface==1 ? 4*x : 0,Material::Dirt});
            world.applyChunk(chunk);
            for (int type : {46,64}) {
                GroundItem item; item.id=3000+type; item.type=ItemType(type);
                item.tileX=4; item.tileY=4; item.ox=type==46 ? .35f : .65f;
                if (surface==2) {item.mineCell=9000; item.floorZ=-6;}
                RenderPart part;part.type=uint8_t(type);item.renderParts={part};
                world.setHeldItem(item.type,true);
                const auto heldRotation=world.heldNode_->getOrientation();
                require((heldRotation*Ogre::Vector3::UNIT_Y).y>.9f,"Held tool is no longer upright");
                world.spawnItem(item);
                auto& instance=world.items_.at(item.id);
                const auto rotation=instance.node->getOrientation();
                const auto position=instance.node->getPosition();
                const auto up=surface==2 ? Ogre::Vector3::UNIT_Y : world.terrainNormalAt(4+item.ox,4+item.oy);
                require(std::abs((rotation*Ogre::Vector3::UNIT_Y).dotProduct(up))<.001f,"Dropped tool shaft is not flat against the ground");
                require(world.heldNode_->getOrientation().equals(heldRotation,Ogre::Radian(.0001f)),"Dropping a tool changed its held pose");
                std::vector<Ogre::Vector3> points;const std::vector<uint32_t>* indices=nullptr;
                require(world.itemWorldMesh(instance,points,indices)&&indices,"Dropped tool lost picking geometry");
                float clearance=1000;
                for (const auto& point:points) {
                    const float ground=surface==2 ? item.floorZ : world.meshSurfaceY(point.x/4,-point.z/4);
                    clearance=std::min(clearance,point.y-ground);
                }
                require(clearance>=.002f && clearance<=.004f,"Dropped tool floats or intersects the ground");
                const auto centre=(points[(*indices)[0]]+points[(*indices)[1]]+points[(*indices)[2]])/3;
                const auto hit=world.pick(Ogre::Ray(centre+up, -up),4+item.ox,4+item.oy);
                require(hit.kind==WorldPick::Kind::Item && hit.id==item.id,"Flat tool cannot be picked up");
                world.spawnItem(item);
                require(world.items_.at(item.id).node->getPosition().squaredDistance(position)<1e-8f &&
                        world.items_.at(item.id).node->getOrientation().equals(rotation,Ogre::Radian(.0001f)),
                        "Dropped pose changes when the item reloads");
                world.setHeldItem(item.type,false);
            }
            if (surface==0) {
                camera->setFOVy(Ogre::Degree(50));
                view->setOrientation(Ogre::Quaternion::IDENTITY);view->setPosition(18,2.4f,-15.3f);
                view->lookAt(Ogre::Vector3(18,.05f,-18),Ogre::Node::TS_WORLD);
                for(int frame=0;frame<3;++frame) {world.tick(1.f/60);root->renderOneFrame();}
                window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-dropped-tools.png").string());
            }
            for (int type : {46,64}) world.removeItem(3000+type);
        }
        std::cout<<"DROP pickaxe and mallet lie flat on terrain and mine floors, retain held poses, remain pickable and reload consistently PASS\n";
    }
    static void run(WorldView& world, Ogre::Root* root, Ogre::Camera* camera,
                    Ogre::SceneNode* view, Ogre::RenderWindow* window) {
        ZoneSnapshot snapshot; snapshot.width=snapshot.height=32; snapshot.waterHeight=-20;
        world.applySnapshot(snapshot);
        ChunkData chunk; chunk.tileW=chunk.tileH=32;
        chunk.corners.assign(33*33,Corner{0,Material::Dirt}); world.applyChunk(chunk);
        Climate climate; climate.timeOfDayMs=climate.dayLengthMs/2; world.applyClimate(climate);
        view->setFixedYawAxis(true);
        camera->setFOVy(Ogre::Degree(50));
        view->setOrientation(Ogre::Quaternion::IDENTITY); view->setPosition(20,7,0); view->lookAt(Ogre::Vector3(20,.5f,-14),Ogre::Node::TS_WORLD);
        int count=0;
        for (const auto& definition:kImportedModels) {
            auto* imported=world.importedModel(definition.type);
            require(imported!=nullptr,"Supplied model failed to import");
            auto mesh=Ogre::MeshManager::getSingleton().getByName(imported->name);
            const auto bounds=mesh->getBounds();
            require(mesh->hasSkeleton() || std::abs(bounds.getMinimum().y)<.001f,"Imported model is not grounded");
            const auto size=bounds.getSize();
            require(size.x>0 && size.y>0 && size.z>0,"Invalid imported bounds");
            GroundItem item; item.id=100+count; item.type=ItemType(definition.type);
            item.tileX=3+count%5; item.tileY=3+(count%10)/5;
            RenderPart part; part.type=definition.type;
            part.sx=part.sy=part.sz=2.f/std::max({size.x,size.y,size.z});
            item.renderParts.push_back(part); world.spawnItem(item);
            auto& instance=world.items_.at(item.id);
            require(instance.importedPart,"Supplied model fell back to a placeholder");
            auto* entity=static_cast<Ogre::Entity*>(instance.node->getAttachedObject(0));
            require(entity->getMesh()->getName()==(definition.type==88 ? "yonder_expansion_"+std::to_string(item.id) : imported->name),"Wrong world model selected");
            auto* pass=entity->getSubEntity(0)->getMaterial()->getTechnique(0)->getPass(0);
            require(pass->getNumTextureUnitStates()==4,"Missing imported texture maps or shadow map");
            std::vector<Ogre::Vector3> points; const std::vector<uint32_t>* indices=nullptr;
            require(world.itemWorldMesh(instance,points,indices)&&indices&&!indices->empty(),"Imported picking geometry missing");
            world.setHeldItem(item.type,true);
            auto* held=static_cast<Ogre::Entity*>(world.heldNode_->getAttachedObject(0));
            require(held->getMesh()->getName()==imported->name,"Held item still uses a placeholder");
            world.setHeldItem(item.type,false);
            if (definition.type==119 || definition.type==121) {
                require(instance.animation!=nullptr,"Animal animation missing");
                const auto before=points;
                root->renderOneFrame();
                instance.movingSeconds=1;
                world.tick(.25f); root->renderOneFrame();
                world.itemWorldMesh(instance,points,indices);
                float movement=0;
                for (size_t i=0;i<points.size();++i) movement+=points[i].squaredDistance(before[i]);

                require(movement>1e-5f,"Animal skin does not animate");
                const float time=instance.animation->getTimePosition();
                item.ox+=.01f; world.spawnItem(item);
                require(std::abs(world.items_.at(item.id).animation->getTimePosition()-time)<.001f,"Animal animation resets on network updates");
            }
            ++count;
            if (count%10==0) {
                for(int frame=0;frame<3;++frame) {world.tick(1.f/60);root->renderOneFrame();}
                window->writeContentsToFile((std::filesystem::temp_directory_path()/
                    ("yonder-models-"+std::to_string(count/10)+".png")).string());
                for(int id=100+count-10;id<100+count;++id)world.removeItem(id);
            }
        }
        // Mixed imported and procedural sections preserve server transforms,
        // materials and picking geometry within a single building mesh.
        GroundItem building; building.id=1000; building.type=ItemType(88);
        building.tileX=building.tileY=4;
        RenderPart wall;wall.type=78;wall.x=-2;wall.sy=.5f;wall.g=.4f;
        RenderPart gate;gate.type=84;gate.x=2;gate.yaw=1.5707963f;
        RenderPart frame;frame.type=89;frame.z=2;
        building.renderParts={wall,gate,frame};world.spawnItem(building);
        auto* entity=static_cast<Ogre::Entity*>(world.items_.at(1000).node->getAttachedObject(0));
        require(entity->getNumSubEntities()==3,"Composite building lost a section");
        require(entity->getSubEntity(0)->getMaterial()->getTechnique(0)->getPass(0)->getFragmentProgramName()=="YonderItemFS","Composite section lost its texture");
        world.tick(1.f/60);root->renderOneFrame();
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-models-building.png").string());
        world.removeItem(1000);
        require(!Ogre::MeshManager::getSingleton().resourceExists("yonder_expansion_1000"),"Composite mesh leaked");
        // At actual gameplay scale, aim directly at a solid stone wall.
        building.renderParts={wall};building.renderParts[0].x=0;building.renderParts[0].sy=1;
        world.spawnItem(building);
        const auto hit=world.pick(Ogre::Ray({18,1,-15},{0,0,-1}),4,4);
        require(hit.kind==WorldPick::Kind::Item && hit.id==1000,"Imported geometry cannot be picked");
        world.removeItem(1000);
        require(world.items_.empty(),"Imported item cleanup failed");
        camera->setFOVy(Ogre::Degree(75));
        view->setOrientation(Ogre::Quaternion::IDENTITY); view->setPosition(18,1.7f,-14); view->lookAt(Ogre::Vector3(18,1,-19),Ogre::Node::TS_WORLD);
        world.setHeldItem(ItemType(64),true);
        for(int frame=0;frame<3;++frame) {world.tick(1.f/60);root->renderOneFrame();}
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-models-held.png").string());
        world.setHeldItem(ItemType(64),false);
        GroundItem animal; animal.id=2000; animal.type=ItemType(121); animal.tileX=animal.tileY=4;
        RenderPart animalPart; animalPart.type=121; animal.renderParts={animalPart};world.spawnItem(animal);
        camera->setFOVy(Ogre::Degree(50));
        view->setOrientation(Ogre::Quaternion::IDENTITY); view->setPosition(21,2,-15);view->lookAt(Ogre::Vector3(18,.7f,-18),Ogre::Node::TS_WORLD);
        world.items_.at(2000).movingSeconds=1;
        for(int frame=0;frame<3;++frame) {world.tick(1.f/60);root->renderOneFrame();}
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-models-deer.png").string());
        world.removeItem(2000);
        buildingPlans(world,root,view,window);
        droppedTools(world,root,camera,view,window);
        world.applySnapshot(snapshot); root->renderOneFrame();
        std::cout<<"MODELS "<<count<<" imports, textures, held items, animal skins, composite states, picking and cleanup PASS\n";
    }
};
}
