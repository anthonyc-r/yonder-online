#pragma once
#include "ImportedModels.h"
#include "ConstructionGeometry.h"
#include <OgreSubEntity.h>
#include <OgreMeshManager.h>
#include <OgreImage.h>
#include <cmath>

namespace yonder {
struct ImportedModelsCheck {
    static void require(bool value, const char* message) {
        if (!value) throw std::runtime_error(message);
    }
    static void inventoryIcon(const std::string& key) {
        Ogre::Image icon;
        icon.load(std::string("icon_")+key+".png", Ogre::RGN_DEFAULT);
        require(icon.getWidth()==64&&icon.getHeight()==64,"Inventory icon must be a low-resolution model render");
        bool visible=false,transparent=false;
        for(unsigned y=0;y<64;++y)for(unsigned x=0;x<64;++x) {
            const auto alpha=icon.getColourAt(x,y,0).a;
            visible|=alpha>.9f;transparent|=alpha<.01f;
            if(x==0||y==0||x==63||y==63)require(alpha<.01f,"Inventory model icon is clipped at its border");
        }
        require(visible&&transparent,"Inventory model icon is empty or lacks transparency");
    }
    static void woodcutting(WorldView& world,Ogre::Root* root,Ogre::SceneNode* view,Ogre::RenderWindow* window) {
        require(world.woodcuttingMeshes_,"Pine-derived meshes were not generated");
        WorldTree pine;pine.id=4900;pine.tileX=8;pine.tileY=8;pine.scale=128;pine.stage=4;pine.yaw=40;
        world.spawnTree(pine);
        auto* node=world.stumpNodes_.at(pine.id);node->_update(true,false);
        auto* stump=static_cast<Ogre::Entity*>(node->getAttachedObject(0));
        require(stump->getMesh()->getName()=="yonder_pine_stump"&&stump->getNumSubEntities()==2,"Stump is missing bark or cut wood");
        const auto centre=node->_getWorldAABB().getCenter();
        auto hit=world.pick(Ogre::Ray(centre+Ogre::Vector3(0,2,0),Ogre::Vector3::NEGATIVE_UNIT_Y),8.5f,8.5f);
        require(hit.kind==WorldPick::Kind::Tree&&hit.id==pine.id,"Derived stump cannot be picked");
        GroundItem fallen;fallen.id=4901;fallen.type=ItemType::FelledTree;fallen.tileX=9;fallen.tileY=8;
        RenderPart part;part.type=22;part.yaw=-1.5707963f;fallen.renderParts={part};world.spawnItem(fallen);
        auto& instance=world.items_.at(fallen.id);
        auto* tree=static_cast<Ogre::Entity*>(instance.node->getAttachedObject(0));
        require(tree->getMesh()->getName()=="yonder_model_felled_pine"&&tree->getNumSubEntities()==1,"Supplied felled pine failed to load");
        require(tree->getSubEntity(0)->getMaterial()->getTechnique(0)->getPass(0)->getNumTextureUnitStates()==4,"Felled pine is missing its texture maps");
        std::vector<Ogre::Vector3> points;const std::vector<uint32_t>* indices=nullptr;
        require(world.itemWorldMesh(instance,points,indices)&&indices,"Felled tree lost picking triangles");
        float clearance=1e9f;
        for(const auto& vertex:world.felledTreeSupport_) {
            const auto v=instance.node->_getFullTransform()*vertex;
            clearance=std::min(clearance,v.y-world.meshSurfaceY(v.x/4,-v.z/4));
        }
        require(clearance>=-.001f&&clearance<.02f,"Felled trunk floats or penetrates the terrain");
        const auto rotation=instance.node->getOrientation();
        const auto trunkAxis=rotation*Ogre::Vector3::NEGATIVE_UNIT_Z;
        require(std::abs(trunkAxis.y)<.15f,"Felled trunk must lie along the ground");
        // The butt itself must be grounded, not merely a distant leaf tip.
        const auto& source=world.meshCpu_.at("yonder_model_felled_pine").verts;
        float buttClearance=1e9f;
        for(size_t i=0;i<source.size();++i)if(std::abs(source[i].z)<.001f)
            buttClearance=std::min(buttClearance,points[i].y-world.meshSurfaceY(points[i].x/4,-points[i].z/4));
        require(buttClearance<.1f,"Felled tree cut end is suspended above the terrain");
        view->setOrientation(Ogre::Quaternion::IDENTITY);view->setPosition(34,10,-14);
        view->lookAt(Ogre::Vector3(32,1,-36),Ogre::Node::TS_WORLD);
        for(int i=0;i<5;++i){world.tick(1.f/60);root->renderOneFrame();}
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-woodcutting-pine.png").string());
        view->setPosition(centre+Ogre::Vector3(1.7f,1.8f,2.3f));view->lookAt(centre,Ogre::Node::TS_WORLD);
        for(int i=0;i<3;++i)root->renderOneFrame();
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-pine-stump.png").string());
        ChunkData slope;slope.tileW=slope.tileH=32;
        for(int y=0;y<=32;++y)for(int x=0;x<=32;++x)slope.corners.push_back(Corner{8*x,Material::Dirt});
        world.applyChunk(slope);
        for(float heading:{-1.5707963f,0.f,1.5707963f})for(float size:{.75f,1.5f}) {
            part.yaw=heading;part.sx=part.sy=part.sz=size;fallen.renderParts={part};world.spawnItem(fallen);
            auto& sloped=world.items_.at(fallen.id);sloped.node->_update(true,false);
            const auto axis=sloped.node->getOrientation()*Ogre::Vector3::NEGATIVE_UNIT_Z;
            // Allow a few degrees of natural resting angle over the terrain's
            // small bumps, while rejecting the old canopy-driven steep tilt.
            require(std::abs(axis.dotProduct(Ogre::Vector3(-.2f,1,0).normalisedCopy()))<.1f,"Felled trunk does not follow the hillside");
            float contact=1e9f,butt=1e9f;
            for(const auto& vertex:world.felledTreeSupport_) {
                const auto v=sloped.node->_getFullTransform()*vertex;
                const float gap=v.y-world.meshSurfaceY(v.x/4,-v.z/4);
                contact=std::min(contact,gap);
                if(std::abs(vertex.z)<.001f)butt=std::min(butt,gap);
            }
            std::cout<<"WOODCUTTING slope "<<heading<<" scale "<<size<<" axis "<<axis<<" contact "<<contact<<" butt "<<butt<<"\n";
            require(contact>=-.001f&&contact<.02f&&butt<.15f,"Scaled felled trunk floats on a slope");
        }
        world.removeItem(fallen.id);world.removeTree(pine.id);
        slope.corners.assign(33*33,Corner{0,Material::Dirt});world.applyChunk(slope);
        require(!world.stumpNodes_.count(pine.id)&&!world.items_.count(fallen.id),"Woodcutting nodes leaked");
        std::cout<<"WOODCUTTING imported felled pine, derived stump, terrain grounding, picking and cleanup PASS\n";
    }
    static void construction(WorldView& world,Ogre::Root* root,Ogre::SceneNode* view,Ogre::RenderWindow* window) {
        for(int type:{73,76,77,78,79,80,81,82,83,84,85})for(float fraction:{.1f,.25f,.5f,1.f}) {
            GroundItem item;item.id=4500;item.type=ItemType(type);item.tileX=item.tileY=4;
            RenderPart part;part.type=uint8_t(type);part.sy=fraction;item.renderParts={part};
            world.spawnItem(item);
            auto& inst=world.items_.at(item.id);
            std::vector<Ogre::Vector3> points;const std::vector<uint32_t>* indices=nullptr;
            require(world.itemWorldMesh(inst,points,indices)&&indices,"Construction lost picking geometry");
            float top=-100,bottom=100,front=100,back=-100;
            for(auto p:points){top=std::max(top,p.y);bottom=std::min(bottom,p.y);front=std::min(front,p.z);back=std::max(back,p.z);}
            if((type==78||type==80||type==82)&&fraction==1.f)require(std::abs(back-front-.32f)<.002f,"Stone section is too thin");
            require(std::abs(top-world.meshSurfaceY(4.5f,4.5f)-expansionVisual(uint8_t(type)).y*fraction)<.002f,"Construction has incorrect cut height");
            require(bottom<=world.meshSurfaceY(4.5f,4.5f),"Wall supports float above ground");
            if(type==77) {
                auto* entity=static_cast<Ogre::Entity*>(inst.node->getAttachedObject(0));
                auto* pass=entity->getSubEntity(0)->getMaterial()->getTechnique(0)->getPass(0);
                require(world.importedModel(77)!=nullptr&&pass->getFragmentProgramName()=="YonderItemFS"&&
                        pass->getNumTextureUnitStates()==4,"Timber wall is missing its supplied mesh or texture maps");
                if(fraction==1.f) {
                    require(std::abs(back-front-.16f)<.002f,"Timber wall does not match wooden house-wall thickness");
                    float left=1e9f,right=-1e9f;
                    for(const auto& p:points){left=std::min(left,p.x);right=std::max(right,p.x);}
                    require(std::abs(right-left-4.f)<.002f,"Timber wall does not span one house-wall slot");
                    for(float x:{16.6f,17.f,18.f,19.f,19.4f}) {
                        const auto hit=world.pick(Ogre::Ray({x,.08f,-17.f},{0,0,-1}),x/4,4.25f);
                        require(hit.id==item.id,"Timber panel has daylight beneath its lower edge");
                    }
                    view->setOrientation(Ogre::Quaternion::IDENTITY);view->setPosition(22,3,-12);
                    view->lookAt(Ogre::Vector3(18,1.4f,-18),Ogre::Node::TS_WORLD);
                    for(int frame=0;frame<3;++frame){world.tick(1.f/60);root->renderOneFrame();}
                    window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-timber-wall.png").string());
                }
            }
            if((type==77||type==78)&&fraction==.25f) {
                const auto hidden=world.pick(Ogre::Ray({18,1.2f,-15},{0,0,-1}),4,4);
                require(hidden.id!=item.id,"Invisible wall top still intercepts picking");
                // Supplied timber has gaps: target a real face, not the old box centre.
                Ogre::Vector3 centre,normal;float largest=0;
                for(size_t i=0;i<indices->size();i+=3) {
                    const auto& a=points[(*indices)[i]];const auto& b=points[(*indices)[i+1]];const auto& c=points[(*indices)[i+2]];
                    const auto n=(b-a).crossProduct(c-a);
                    if(n.squaredLength()>largest){largest=n.squaredLength();centre=(a+b+c)/3;normal=n.normalisedCopy();}
                }
                require(largest>0,"Built lower wall has no pickable faces");
                const auto visible=world.pick(Ogre::Ray(centre+normal*.1f,-normal),centre.x/4,-centre.z/4);
                require(visible.id==item.id,"Built lower wall cannot be picked");
            }
            world.removeItem(item.id);
        }
        // A gallery at real gameplay scale shows intact features at each stage.
        for(int stage=0;stage<4;++stage) {
            GroundItem wall;wall.id=4600+stage;wall.type=ItemType(78);wall.tileX=3+stage;wall.tileY=4;
            RenderPart part;part.type=78;part.sy=(stage+1)*.25f;wall.renderParts={part};world.spawnItem(wall);
        }
        PlayerState builder;builder.id=4700;builder.name="Builder";builder.x=7;builder.y=4.5f;builder.z=0;
        world.addPlayer(builder,false);
        view->setOrientation(Ogre::Quaternion::IDENTITY);view->setPosition(23,5,1);
        view->lookAt(Ogre::Vector3(22,1.2f,-18),Ogre::Node::TS_WORLD);
        for(int frame=0;frame<4;++frame){world.tick(1.f/60);root->renderOneFrame();}
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-construction-stages.png").string());
        for(int stage=0;stage<4;++stage)world.removeItem(4600+stage);
        world.removePlayer(4700);
        GroundItem fitted;fitted.id=4800;fitted.type=ItemType(77);fitted.tileX=fitted.tileY=4;
        RenderPart panel;panel.type=77;fitted.renderParts={panel};world.spawnItem(fitted);
        world.setCorner(4,4,-10,Material::Dirt);
        world.setCorner(5,4,-10,Material::Dirt);
        std::vector<Ogre::Vector3> fittedPoints;const std::vector<uint32_t>* fittedIndices=nullptr;
        require(world.itemWorldMesh(world.items_.at(fitted.id),fittedPoints,fittedIndices),"Wall lost geometry after terrain edit");
        float lowest=100;for(const auto& p:fittedPoints)lowest=std::min(lowest,p.y);
        require(lowest<-.4f,"Wall footing did not refresh after digging");
        world.removeItem(fitted.id);
        world.setCorner(4,4,0,Material::Dirt);world.setCorner(5,4,0,Material::Dirt);
        std::cout<<"CONSTRUCTION true cuts, full wall height, imported/procedural models and picking PASS\n";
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
            require(height>1.09f && height<1.11f,"Plan border lost its upright proportions");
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
        plan.renderParts.clear();RenderPart tile;tile.type=88;plan.renderParts.push_back(tile);
        for(int edge=0;edge<4;++edge){RenderPart frame;frame.type=89;
            if(edge<2)frame.z=edge?2:-2;else {frame.x=edge==2?-2:2;frame.yaw=1.5707963f;}
            plan.renderParts.push_back(frame);}
        world.spawnItem(plan);
        auto* framed=static_cast<Ogre::Entity*>(world.items_.at(plan.id).node->getAttachedObject(0));
        require(framed->getNumSubEntities()==4,"Finished plan draws duplicate borders beneath its frames");
        for(unsigned i=0;i<framed->getNumSubEntities();++i)
            require(framed->getSubEntity(i)->getMaterial()->getTechnique(0)->getPass(0)->getFragmentProgramName()=="YonderItemFS","White placeholder frame overlays the textured border");
        world.removeItem(plan.id);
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
    static void animals(WorldView& world,Ogre::Root* root,Ogre::SceneNode* view,Ogre::RenderWindow* window) {
        view->setOrientation(Ogre::Quaternion::IDENTITY);view->setPosition(51,13,-32);
        view->lookAt(Ogre::Vector3(51,1,-54),Ogre::Node::TS_WORLD);
        int n=0;
        for (int type:{119,121,146,148,150,152}) {
            GroundItem animal;animal.id=(5ULL<<56)|uint64_t(type);animal.type=ItemType(type);
            animal.tileX=10+(n%3)*2;animal.tileY=12+(n/3)*2;animal.ox=animal.oy=.5f;
            RenderPart part;part.type=uint8_t(type);part.targetKind=11;animal.renderParts={part};world.spawnItem(animal);
            auto* node=world.items_.at(animal.id).node;require(node,"Animal model missing");
            auto* entity=static_cast<Ogre::Entity*>(node->getAttachedObject(0));
            require(entity->hasSkeleton() && world.items_.at(animal.id).animation,"Animated animal import failed");
            require(entity->getMesh()->getName()==std::string("yonder_model_")+expansionVisual(uint8_t(type)).name,"Animal used fallback geometry");
            view->setPosition(float(animal.tileX)*4+2,4,-float(animal.tileY)*4+7);
            view->lookAt(Ogre::Vector3(float(animal.tileX)*4+2,1,-float(animal.tileY)*4-2),Ogre::Node::TS_WORLD);
            std::vector<Ogre::Vector3> before,after;const std::vector<uint32_t>* triangles=nullptr;
            root->renderOneFrame();
            require(world.itemWorldMesh(world.items_.at(animal.id),before,triangles),"Animal picking mesh missing");
            // Use a real skinned triangle and the server's animal descriptor.
            // A default item descriptor hides accidental remapping to tile 0,0.
            const auto a=before[(*triangles)[0]],b=before[(*triangles)[1]],c=before[(*triangles)[2]];
            const auto normal=(b-a).crossProduct(c-a).normalisedCopy();
            const auto centre=(a+b+c)/3.f;
            const auto picked=world.pick(Ogre::Ray(centre+normal*.1f,-normal),animal.tileX+.5f,animal.tileY+.5f);
            require(picked.kind==WorldPick::Kind::Item&&picked.id==animal.id,"Animal picking remapped its entity to a terrain tile");
            require((node->getOrientation()*Ogre::Vector3::UNIT_Z).z<-.99f,"Animal faces south for northward heading");
            root->renderOneFrame();
            world.items_.at(animal.id).movingSeconds=1;
            world.tick(.25f);root->renderOneFrame();
            require(world.itemWorldMesh(world.items_.at(animal.id),after,triangles),"Animated picking mesh missing");
            float deformation=0;
            for(size_t i=0;i<before.size();++i)deformation+=before[i].squaredDistance(after[i]);
            std::cout<<"ANIMAL "<<type<<" deformation "<<deformation<<" phase "<<world.items_.at(animal.id).animation->getTimePosition()<<std::endl;
            require(deformation>1e-5f,"Animal skin did not deform");
            const float phase=world.items_.at(animal.id).animation->getTimePosition();
            animal.ox=.75f;animal.renderParts[0].yaw=1.f;animal.renderParts[0].sx=animal.renderParts[0].sy=animal.renderParts[0].sz=.7f;
            world.spawnItem(animal);require(world.items_.at(animal.id).node==node,"Animal movement rebuilt geometry");
            require(std::abs(world.items_.at(animal.id).animation->getTimePosition()-phase)<.001f,"Animal movement reset animation phase");
            animal.renderParts[0].sx=animal.renderParts[0].sy=animal.renderParts[0].sz=1;
            world.spawnItem(animal);
            ++n;
        }
        // A one-second network interval must not be played as a quarter-second sprint.
        auto& bear=world.items_.at((5ULL<<56)|148ULL);
        world.tick(1.f);auto moved=bear.def;moved.ox+=.5f;
        world.spawnItem(moved);const auto start=bear.node->getPosition(),goal=bear.animalTo;
        require(std::abs(bear.animalDuration-1.f)<.001f,"Sparse updates retain fixed sprint duration");
        world.tick(.25f);
        require(bear.node->getPosition().distance(start)<goal.distance(start)*.3f,"Animal traversed sparse update too quickly");
        world.spawnItem(moved);world.tick(.25f);
        require(bear.node->getPosition().distance(start)<=goal.distance(start)*.51f,"Duplicate snapshot accelerated movement");
        std::vector<std::tuple<EntityId,Ogre::SceneNode*,float>> retained;
        Incoming begin;begin.revision=123;begin.chunk.tileW=begin.chunk.tileH=32;
        begin.chunk.corners.assign(33*33,Corner{0,Material::Dirt});
        Incoming page;page.revision=123;page.pageLast=true;
        for(int type:{119,121,146,148,150,152}) {
            const auto id=(5ULL<<56)|uint64_t(type);auto& instance=world.items_.at(id);
            retained.emplace_back(id,instance.node,instance.animation->getTimePosition());page.chunk.items.push_back(instance.def);
        }
        world.beginChunk(begin);world.applyObjectPage(page);
        for(const auto& [id,node,phase]:retained) {
            require(world.items_.at(id).node==node,"Chunk refresh recreated animal node");
            require(std::abs(world.items_.at(id).animation->getTimePosition()-phase)<.001f,"Chunk refresh reset animal animation");
        }
        view->setOrientation(Ogre::Quaternion::IDENTITY);view->setPosition(51,13,-32);
        view->lookAt(Ogre::Vector3(51,1,-54),Ogre::Node::TS_WORLD);
        for(int i=0;i<20;++i){world.tick(1.f/60);root->renderOneFrame();}
        window->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-animals.png").string());
        begin.revision=page.revision=124;page.chunk.items.pop_back();
        world.beginChunk(begin);world.applyObjectPage(page);
        require(world.items_.count((5ULL<<56)|152ULL)==0,"Completed refresh retained departed animal");
        require(world.animalRefresh_.empty(),"Animal refresh retained completed reconciliation state");
        for(int type:{119,121,146,148,150,152})world.removeItem((5ULL<<56)|uint64_t(type));
        std::cout<<"ANIMALS six imported skins, deformation, movement phase continuity, node reuse and cleanup PASS\n";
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
        if(std::getenv("YONDER_RENDER_ANIMALS")){animals(world,root,view,window);return;}
        view->setOrientation(Ogre::Quaternion::IDENTITY); view->setPosition(20,7,0); view->lookAt(Ogre::Vector3(20,.5f,-14),Ogre::Node::TS_WORLD);
        inventoryIcon("crude_knife");inventoryIcon("wooden_wall");
        int count=0;
        for (const auto& definition:kImportedModels) {
            inventoryIcon(definition.key);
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
            require(entity->getMesh()->getName()==((definition.type==88 || constructionWall(definition.type)) ? "yonder_expansion_"+std::to_string(item.id) : imported->name),"Wrong world model selected");
            auto* pass=entity->getSubEntity(0)->getMaterial()->getTechnique(0)->getPass(0);
            require(pass->getNumTextureUnitStates()==4,"Missing imported texture maps or shadow map");
            std::vector<Ogre::Vector3> points; const std::vector<uint32_t>* indices=nullptr;
            require(world.itemWorldMesh(instance,points,indices)&&indices&&!indices->empty(),"Imported picking geometry missing");
            world.setHeldItem(item.type,true);
            auto* held=static_cast<Ogre::Entity*>(world.heldNode_->getAttachedObject(0));
            require(held->getMesh()->getName()==imported->name,"Held item still uses a placeholder");
            world.setHeldItem(item.type,false);
            if (definition.type==119 || definition.type==121 || definition.type==146 || definition.type==148 || definition.type==150 || definition.type==152) {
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
            if (count%10==0 || count==int(std::size(kImportedModels))) {
                for(int frame=0;frame<3;++frame) {world.tick(1.f/60);root->renderOneFrame();}
                window->writeContentsToFile((std::filesystem::temp_directory_path()/
                    ("yonder-models-"+std::to_string((count+9)/10)+".png")).string());
                const int batch=count%10 ? count%10 : 10;
                for(int id=100+count-batch;id<100+count;++id)world.removeItem(id);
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
        animals(world,root,view,window);
        woodcutting(world,root,view,window);
        construction(world,root,view,window);
        buildingPlans(world,root,view,window);
        droppedTools(world,root,camera,view,window);
        world.applySnapshot(snapshot); root->renderOneFrame();
        std::cout<<"MODELS "<<count<<" imports, textures, held items, animal skins, composite states, picking and cleanup PASS\n";
    }
};
}
