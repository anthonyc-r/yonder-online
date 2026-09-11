#include "WorldView.h"
#include "ExpansionVisuals.h"
#include <OgreApplicationContext.h>
#include <OgreOverlaySystem.h>
#include <OgreRTShaderSystem.h>
#include <OgreHardwarePixelBuffer.h>
#include <OgreRenderTexture.h>
#include <algorithm>
#include <chrono>
#include <iostream>
#include <filesystem>
#include <memory>
#include "AtmosphereCheck.h"
#include "WaterCheck.h"
#include "DistantTerrainCheck.h"
#include "TreeCardCheck.h"
#include "TreeStreamingCheck.h"
#include "ImportedModelsCheck.h"
#include "GroundSurfacesCheck.h"
#include "LightSourcesCheck.h"

namespace yonder {
struct MiningEntranceCheck {
    static void seam(WorldView& world,const GroundItem& item) {
        const auto& mesh=world.meshCpu_.at("yonder_mine_"+std::to_string(item.id));
        constexpr int dx[]={0,1,0,-1},dy[]={1,0,-1,0};
        for(int side=0;side<4;++side)for(int sample=0;sample<=8;++sample) {
            const float along=-2.f+.5f*sample;
            const float x=2*dx[side]+along*dy[side],z=-2*dy[side]+along*dx[side];
            const float h=world.meshSurfaceY(item.tileX+.5f+x/4,item.tileY+.5f-z/4)-item.mine.floor;
            bool joined=false;
            for(auto index:mesh.idx)
                if((mesh.verts[index]-Ogre::Vector3(x,h,z)).squaredLength()<1e-8f){joined=true;break;}
            if(!joined)throw std::runtime_error("Mine lip does not meet rendered terrain samples");
        }
    }
};
}

// Offline, deterministic walk: no server, account, or saved game is touched.
class Benchmark : public OgreBites::ApplicationContext {
public:
    explicit Benchmark(std::string plugins, bool forest, bool retina)
        : OgreBites::ApplicationContext("YonderBenchmark"), plugins_(std::move(plugins)),
          forest_(forest), retina_(retina) {}
    void createRoot() override {
        mRoot = OGRE_NEW Ogre::Root("", "", (std::filesystem::temp_directory_path() / "yonder-render-benchmark.log").string());
        mRoot->loadPlugin(plugins_ + "/RenderSystem_GL3Plus");
        mRoot->loadPlugin(plugins_ + "/Codec_STBI");
        mOverlaySystem = OGRE_NEW Ogre::OverlaySystem();
    }
    bool oneTimeConfig() override {
        auto* rs = mRoot->getAvailableRenderers().front();
        mRoot->setRenderSystem(rs);
        rs->setConfigOption("Full Screen", "No");
        rs->setConfigOption("Video Mode", forest_ ? "1280 x 720" : "960 x 540");
        rs->setConfigOption("VSync", "No");
        rs->setConfigOption("FSAA", "4");
#ifdef __APPLE__
        if (forest_) rs->setConfigOption("Content Scaling Factor", retina_ ? "2.0" : "1.0");
#endif
        return true;
    }
    void locateResources() override {
        auto& rg = Ogre::ResourceGroupManager::getSingleton();
        rg.addResourceLocation(OGRE_MEDIA_DIR "/Main", "FileSystem", Ogre::RGN_DEFAULT);
        rg.addResourceLocation(OGRE_MEDIA_DIR "/RTShaderLib", "FileSystem", Ogre::RGN_DEFAULT);
        rg.addResourceLocation(YONDER_ASSET_DIR, "FileSystem", Ogre::RGN_DEFAULT);
    }
    void shutdown() override {
        world_.shutdown();
        // Cleanup must be repeatable, including the later member destructor.
        world_.shutdown();
        OgreBites::ApplicationContext::shutdown();
    }
    void run(bool slopes, bool shadows, bool atmosphere, bool water, bool distant, bool trees, bool streaming, bool resize, bool expansion, bool mining, bool models, bool surfaces, bool lights) {
        auto* scene = mRoot->createSceneManager();
        Ogre::RTShader::ShaderGenerator::getSingleton().addSceneManager(scene);
        auto& world = world_;
        world.init(scene);
        auto* camera = scene->createCamera("benchmark_camera");
        camera->setNearClipDistance(0.08f);
        camera->setFarClipDistance(12000.f);
        camera->setFOVy(Ogre::Degree(75));
        camera->setAutoAspectRatio(true);
        auto* view = world.cameraPivot()->createChildSceneNode();
        view->attachObject(camera);
        world.bindView(view);
        getRenderWindow()->addViewport(camera);
        if(lights) { yonder::LightSourcesCheck::run(world,mRoot,camera,view,getRenderWindow()); return; }
        if(surfaces) { yonder::GroundSurfacesCheck::run(world,mRoot,camera,view,getRenderWindow()); return; }
        if(models) { yonder::ImportedModelsCheck::run(world,mRoot,camera,view,getRenderWindow()); return; }
        if(mining) {
            yonder::ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.waterHeight=-20;
            world.applySnapshot(snapshot);yonder::ChunkData chunk;chunk.tileW=chunk.tileH=32;
            chunk.corners.assign(33*33,yonder::Corner{100,yonder::Material::Rock});world.applyChunk(chunk);
            yonder::Climate climate;climate.timeOfDayMs=climate.dayLengthMs/2;world.applyClimate(climate);
            for(int i=0;i<8;++i){yonder::GroundItem cell;cell.id=100+i;cell.type=yonder::ItemType(145);cell.tileX=10;cell.tileY=10+i;
                cell.mine.present=true;cell.mine.status=1;cell.mine.dir=0;cell.mine.entrance=i<4;
                cell.mine.floor=10.f-std::min(i,4);cell.mine.rise=i<4?-1.f:0.f;
                cell.mine.openFaces=(i?4:0)|(i<7?1:0);cell.mine.supported=i%2==0;world.spawnItem(cell);}
            yonder::GroundItem candle;candle.id=200;candle.type=yonder::ItemType(133);candle.tileX=10;candle.tileY=16;
            candle.mineCell=106;candle.floorZ=6;candle.lightSeconds=3600;candle.ox=.8f;
            yonder::RenderPart wax;wax.type=133;candle.renderParts.push_back(wax);world.spawnItem(candle);
            yonder::PlayerState miner;miner.id=300;miner.name="Second miner";miner.x=10.25f;miner.y=17.1f;miner.z=6.05f;
            world.addPlayer(miner,false);world.setHeldItem(yonder::ItemType(64),true);
            world.updateLighting(10.5f,16.5f,6.f,3600.f,0);
            view->setPosition(42,7.65f,-64.2f);view->lookAt(Ogre::Vector3(42,7.1f,-72),Ogre::Node::TS_WORLD);
            for(int i=0;i<20;++i){world.tick(1.f/60);mRoot->renderOneFrame();}
            getRenderWindow()->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-mining-underground.png").string());
            const auto hit=world.pick(camera->getCameraToViewportRay(.5f,.5f),10.5f,16.05f);
            if(hit.kind!=yonder::WorldPick::Kind::Mine)throw std::runtime_error("underground picking failed");
            view->setPosition(42,13.f,-32);view->lookAt(Ogre::Vector3(42,7.f,-54),Ogre::Node::TS_WORLD);
            for(int i=0;i<10;++i){world.tick(1.f/60);mRoot->renderOneFrame();}
            getRenderWindow()->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-mining-entrance.png").string());
            // Compare the same enclosed view with no light, carried candle, and
            // a placed source. Read framebuffer luminance so shader regressions
            // cannot pass merely because the meshes were created.
            world.removeItem(200);world.removePlayer(300);world.setHeldItem(yonder::ItemType(64),false);
            view->setPosition(42,7.65f,-64.2f);view->lookAt(Ogre::Vector3(42,7.1f,-72),Ogre::Node::TS_WORLD);
            auto mineExposure=[&](float carried,const char* filename) {
                world.updateLighting(10.5f,16.05f,6.f,carried,0);
                for(int i=0;i<5;++i){world.tick(1.f/60);mRoot->renderOneFrame();}
                auto* window=getRenderWindow();
                window->writeContentsToFile((std::filesystem::temp_directory_path()/filename).string());
                const unsigned w=window->getWidth(),h=window->getHeight();
                std::vector<uint8_t> pixels(size_t(w)*h*4);
                const Ogre::PixelBox box(w,h,1,Ogre::PF_BYTE_RGBA,pixels.data());
                window->copyContentsToMemory(Ogre::Box(0,0,w,h),box,Ogre::RenderTarget::FB_FRONT);
                double sum=0;unsigned count=0;
                for(unsigned y=h/4;y<h*3/4;++y)for(unsigned x=w/4;x<w*3/4;++x) {
                    const auto i=(size_t(y)*w+x)*4;
                    sum+=(pixels[i]+pixels[i+1]+pixels[i+2])/765.0;++count;
                }
                return sum/count;
            };
            const auto dark=mineExposure(0,"yonder-mining-dark.png");
            const auto lit=mineExposure(3600,"yonder-mining-candle.png");
            world.spawnItem(candle);
            const auto placed=mineExposure(0,"yonder-mining-placed-light.png");
            const auto combined=mineExposure(3600,"yonder-mining-overlap.png");
            if(combined<std::max(lit,placed)+.003)throw std::runtime_error("Mine lights did not accumulate");
            std::cout<<"MINING exposure dark="<<dark<<" candle="<<lit<<" placed="<<placed<<"\n";
            if(dark>.12||lit<dark+.005||placed<dark+.005)throw std::runtime_error("Mine light falloff failed");
            world.removeItem(200);
            yonder::GroundItem rubble;rubble.id=107;rubble.type=yonder::ItemType(145);rubble.tileX=10;rubble.tileY=17;
            rubble.mine.present=true;rubble.mine.floor=6;rubble.mine.status=2;rubble.mine.openFaces=5;
            yonder::GroundItem beyond=rubble;beyond.id=108;beyond.tileY=18;beyond.mine.status=1;beyond.mine.openFaces=4;
            world.spawnItem(beyond);
            world.spawnItem(rubble);mineExposure(3600,"yonder-mining-rubble.png");
            auto lightLevel=[&](const char* name) {
                auto material=Ogre::MaterialManager::getSingleton().getByName(name);
                auto params=material->getTechnique(0)->getPass(0)->getFragmentProgramParameters();
                const auto* def=params->_findNamedConstantDefinition("mineLight",false);
                return *params->getFloatPointer(def->physicalIndex);
            };
            if(lightLevel("yonder_mine_107_face4")<.01f||lightLevel("yonder_mine_108_face4")>.0031f)
                throw std::runtime_error("Rubble must receive light without passing it through");
            world.removeItem(108);
            yonder::GroundItem unfinished=rubble;unfinished.id=500;unfinished.tileX=12;unfinished.tileY=10;
            unfinished.mine.floor=10;unfinished.mine.entrance=true;unfinished.mine.status=0;
            world.spawnItem(unfinished);
            if(Ogre::MeshManager::getSingleton().resourceExists("yonder_mine_500"))
                throw std::runtime_error("Unfinished excavation created visible geometry");
            world.removeItem(500);
            for(int i=0;i<8;++i)world.removeItem(100+i);
            // A roofless cut into a hillside must light the floor, even below
            // the old surface. Frame only the floor to exclude bright terrain.
            for(int y=0;y<=32;++y)for(int x=0;x<=32;++x)
                chunk.corners[y*33+x].height=100+(y-10)*20;
            world.applyChunk(chunk);
            yonder::GroundItem approach;approach.id=600;approach.type=yonder::ItemType(145);
            approach.tileX=10;approach.tileY=10;approach.mine.present=true;
            approach.mine.status=1;approach.mine.floor=10;approach.mine.rise=-1;
            approach.mine.entrance=true;world.spawnItem(approach);
            yonder::MiningEntranceCheck::seam(world,approach);
            view->setPosition(42,10.4f,-41.95f);view->lookAt(Ogre::Vector3(42,9.5f,-42),Ogre::Node::TS_WORLD);
            const auto daylight=mineExposure(0,"yonder-mining-daylight-floor.png");
            std::cout<<"MINING open hillside floor exposure="<<daylight<<"\n";
            if(daylight<.06)throw std::runtime_error("Roofless entrance floor lost daylight");
            view->setPosition(42,13,-34);view->lookAt(Ogre::Vector3(42,10,-42),Ogre::Node::TS_WORLD);
            mineExposure(0,"yonder-mining-hillside.png");
            world.setCorner(11,11,135,yonder::Material::Rock);
            yonder::MiningEntranceCheck::seam(world,approach);
            // A neighbouring sample affects the smoothed bank too.
            world.setCorner(12,11,150,yonder::Material::Rock);
            yonder::MiningEntranceCheck::seam(world,approach);
            chunk.corners[11*33+11].height=140;
            world.applyChunk(chunk);
            yonder::MiningEntranceCheck::seam(world,approach);
            world.removeItem(600);
            std::cout<<"MINING ramps, entrance, supports, light, picking and release PASS\n";return;
        }
        if (expansion) {
            yonder::ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.waterHeight=-20;
            world.applySnapshot(snapshot);
            yonder::ChunkData chunk;chunk.tileW=chunk.tileH=32;
            chunk.corners.assign(33*33,yonder::Corner{0,yonder::Material::Dirt});world.applyChunk(chunk);
            yonder::Climate climate;climate.timeOfDayMs=climate.dayLengthMs/2;world.applyClimate(climate);
            for(int id=23;id<yonder::kItemTypeCount;++id) {
                yonder::GroundItem item;item.id=uint64_t(id);item.type=yonder::ItemType(id);
                item.tileX=3+((id-23)%11)*2;item.tileY=3+((id-23)/11)*2;
                yonder::RenderPart part;part.type=uint8_t(id);const auto v=yonder::expansionVisual(part.type);part.sx=part.sy=part.sz=1.5f/std::max({v.x,v.y,v.z});item.renderParts.push_back(part);world.spawnItem(item);
            }
            for(int state=0;state<9;++state) {
                yonder::GroundItem item;item.id=1000+state;item.tileX=3+state*2;item.tileY=28;
                yonder::RenderPart part;part.type=state==0?89:state<5?84:state<8?97:136;
                // Server descriptor fixtures: frame, partial, complete, damaged,
                // open, seedling, mature, dead and lit, without client rules.
                if(state==1)part.sy=.35f;
                if(state==3){part.g=.4f;part.b=.4f;}
                if(state==4)part.yaw=1.5707963f;
                if(state==5)part.sy=.15f;
                if(state==7){part.r=.5f;part.g=.25f;part.b=.1f;}
                item.type=yonder::ItemType(part.type);item.renderParts.push_back(part);
                if(state==8){yonder::RenderPart flame;flame.type=133;flame.y=.3f;flame.r=1;flame.g=.5f;flame.b=.1f;item.renderParts.push_back(flame);}
                world.spawnItem(item);
            }
            view->setPosition(32,40,22);view->lookAt(Ogre::Vector3(32,0,-28),Ogre::Node::TS_WORLD);
            for(int i=0;i<12;++i){world.tick(1.f/60);mRoot->renderOneFrame();}
            getRenderWindow()->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-expansion-gallery.png").string());
            for(int id=23;id<yonder::kItemTypeCount;++id)world.removeItem(uint64_t(id));
            for(int state=0;state<9;++state)world.removeItem(1000+state);
            world.applySnapshot(snapshot);mRoot->renderOneFrame();
            world.setHeldItem(yonder::ItemType(155),true,yonder::ItemMaterial::Pine);
            yonder::CombatState combat;combat.actor=1;combat.mainHand=155;combat.offHand=156;
            combat.phase=2;combat.stance=1;combat.remainingMs=600;
            world.setCombatView(combat);
            for(int i=0;i<15;++i) {world.tick(1.f/60);mRoot->renderOneFrame();}
            getRenderWindow()->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-combat-equipment.png").string());
            world.setCombatView({});world.setHeldItem(yonder::ItemType(155),false);mRoot->renderOneFrame();
            std::cout<<"EXPANSION combat equipment and all placeholders rendered and released PASS\n";return;
        }
        if (resize) {
            for (unsigned width : {640u, 800u, 960u, 640u, 640u, 256u, 1024u}) {
                world.resizeReflection(width, width / 2);
                auto texture = Ogre::TextureManager::getSingleton().getByName("YonderReflect");
                auto* target = texture->getBuffer()->getRenderTarget();
                if (mRoot->getRenderSystem()->getRenderTarget(target->getName()) != target)
                    throw std::runtime_error("Reflection target lost after resize");
                auto water = Ogre::MaterialManager::getSingleton().getByName("YonderWater");
                if (water->getTechnique(0)->getPass(0)->getTextureUnitState(1)->_getTexturePtr() != texture)
                    throw std::runtime_error("Water retained stale reflection texture");
                world.updatePostParams(camera);
                mRoot->renderOneFrame();
            }
            std::cout << "RESIZE repeated reflection recreation PASS\n";
            return;
        }
        if (streaming) {
            checkTreeStreaming(world, mRoot);
            return;
        }
        if (trees) {
            checkTreeCards(world, scene, camera, view, getRenderWindow(), mRoot);
            return;
        }
        if (distant) {
            checkDistantTerrain(world, scene, camera, view, getRenderWindow(), mRoot);
            return;
        }
        if (water) {
            yonder::ZoneSnapshot shore;shore.width=shore.height=32;shore.waterHeight=0;
            world.applySnapshot(shore);yonder::ChunkData bank;bank.tileW=bank.tileH=32;
            for(int y=0;y<=32;++y)for(int x=0;x<=32;++x) {
                const float height=(x-16)*.45f+.5f*std::sin(y*.45f)+.25f*std::cos(y*.81f);
                bank.corners.push_back(yonder::Corner{int32_t(std::lround(height*10)),yonder::Material::Sand});
            }
            world.applyChunk(bank);
            yonder::Climate noon;noon.timeOfDayMs=noon.dayLengthMs/2;world.applyClimate(noon);
            view->setPosition(36,3,-40);view->lookAt(Ogre::Vector3(68,0,-70),Ogre::Node::TS_WORLD);
            for(int i=0;i<8;++i){world.tick(1.f/60);world.updateReflection(camera);mRoot->renderOneFrame();}
            getRenderWindow()->writeContentsToFile((std::filesystem::temp_directory_path()/"yonder-water-shoreline.png").string());
            yonder::ZoneSnapshot empty;empty.width=empty.height=32;empty.waterHeight=0;world.applySnapshot(empty);
            checkWater(world, scene, view, getRenderWindow(), mRoot);
            return;
        }
        if (atmosphere) {
            checkAtmosphere(world, scene, camera, view, getRenderWindow(), mRoot);
            return;
        }
        yonder::ZoneSnapshot snapshot;
        snapshot.width = snapshot.height = 96;
        snapshot.waterHeight = -100;
        world.applySnapshot(snapshot);
        uint32_t id = 1;
        for (int cy = 0; cy < 3; ++cy) {
            for (int cx = 0; cx < 3; ++cx) {
                yonder::ChunkData chunk;
                chunk.x = cx; chunk.y = cy;
                chunk.tileW = chunk.tileH = 32;
                chunk.corners.assign(33 * 33, yonder::Corner{0, shadows ? yonder::Material::Sand : yonder::Material::Grass});
                if (slopes) {
                    const yonder::Material materials[] = {yonder::Material::Grass, yonder::Material::Dirt,
                        yonder::Material::Sand, yonder::Material::Peat, yonder::Material::Rock, yonder::Material::Clay};
                    for (int y = 0; y <= 32; ++y) {
                        for (int x = 0; x <= 32; ++x) {
                            const int wx = cx * 32 + x, wy = cy * 32 + y;
                            chunk.corners[y * 33 + x] = {
                                int32_t(240 + 225 * std::sin(float(wx) * 0.13f)), materials[(wy / 9) % 6]};
                        }
                    }
                }
                for (int y = forest_ ? 0 : 2; y < 32; y += forest_ ? 1 : 5) {
                    for (int x = forest_ ? 0 : 2; x < 32; x += forest_ ? 1 : 5) {
                        if (shadows && !(cy == 1 && cx == 1 && y == 17 && (x == 7 || x == 17 || x == 27))) continue;
                        yonder::WorldTree tree;
                        tree.id = id++; tree.tileX = cx * 32 + x; tree.tileY = cy * 32 + y;
                        tree.yaw = uint8_t(tree.id * 73); tree.scale = uint8_t(100 + tree.id % 55);
                        chunk.trees.push_back(tree);
                    }
                }
                world.applyChunk(chunk);
            }
        }
        std::cout << "BENCH scene trees=" << id - 1
                  << " framebuffer=" << getRenderWindow()->getWidth() << "x" << getRenderWindow()->getHeight()
                  << " fsaa=" << getRenderWindow()->getFSAA() << "\n";
        if (shadows) view->pitch(Ogre::Degree(-22));
        using Clock = std::chrono::steady_clock;
        auto report = [](const char* name, std::vector<double> samples) {
            std::sort(samples.begin(), samples.end());
            double sum = 0; for (auto v : samples) sum += v;
            std::cout << "BENCH " << name << " mean_ms=" << sum / samples.size()
                      << " p95_ms=" << samples[samples.size() * 95 / 100]
                      << " max_ms=" << samples.back() << '\n';
        };
        std::vector<double> ticks, picks, frames, stationary, walking;
        double triangles = 0, batches = 0;
        // Pause first to separate sustained drawing cost from movement/LOD work.
        const int stationaryFrames = forest_ ? 240 : 0;
        for (int i = -45; i < (forest_ ? 480 : 240); ++i) {
            pollEvents();
            const float x = 48.f;
            const float y = shadows ? 30.f : 28.f + float(std::max(0, i - stationaryFrames)) * 0.12f;
            world.cameraPivot()->setPosition(world.playerOgrePos(x, y, world.terrainY(x, y) + (shadows ? 14.f : 1.7f)));
            const auto start = Clock::now();
            const auto ray = camera->getCameraToViewportRay(0.5f, 0.5f);
            auto pick = world.pick(ray, x, y);
            world.setHighlight(pick, camera);
            const auto picked = Clock::now();
            world.tick(1.f / 60.f);
            world.updatePostParams(camera);
            const auto ticked = Clock::now();
            mRoot->renderOneFrame();
            const auto end = Clock::now();
            if (i >= 0) {
                picks.push_back(std::chrono::duration<double, std::milli>(picked - start).count());
                ticks.push_back(std::chrono::duration<double, std::milli>(ticked - picked).count());
                frames.push_back(std::chrono::duration<double, std::milli>(end - start).count());
                (i < stationaryFrames ? stationary : walking).push_back(frames.back());
                triangles += getRenderWindow()->getStatistics().triangleCount;
                batches += getRenderWindow()->getStatistics().batchCount;
            }
            if (i >= 0 && std::chrono::duration<double, std::milli>(ticked - picked).count() > 15)
                std::cout << "BENCH slow_tick frame=" << i << " ms=" << std::chrono::duration<double, std::milli>(ticked - picked).count() << "\n";

        }
        // GPU readback belongs after timing so it cannot perturb later samples.
        getRenderWindow()->writeContentsToFile((std::filesystem::temp_directory_path() / "yonder-benchmark.png").string());
        if (forest_) { report("stationary_frame", stationary); report("walking_frame", walking); }
        std::cout << "BENCH geometry mean_triangles=" << triangles / frames.size()
                  << " mean_batches=" << batches / frames.size() << "\n";
        report("pick_and_highlight", picks); report("world_tick", ticks); report("frame", frames);
        if (shadows) {
            auto* shadowCamera = scene->getShadowTexture(0)->getBuffer()->getRenderTarget()
                ->getViewport(0)->getCamera();
            // Camera getters otherwise report Ogre's separate caster-culling frustum.
            const auto shadowProjection = shadowCamera->getProjectionMatrix();
            auto params = Ogre::MaterialManager::getSingleton().getByName("YonderTerrainSplat")
                ->getTechnique(0)->getPass(0)->getFragmentProgramParameters();
            const auto* bias = params->_findNamedConstantDefinition("shadowDepthBias", false);
            if (!bias) throw std::runtime_error("Shadow receiver is missing its depth bias");
            for (float nearClip : {0.02f, 0.5f}) {
                camera->setNearClipDistance(nearClip);
                mRoot->renderOneFrame();
                const float depthRange = shadowCamera->Ogre::Frustum::getFarClipDistance() - shadowCamera->Ogre::Frustum::getNearClipDistance();
                const float biasMetres = *params->getFloatPointer(bias->physicalIndex) * depthRange;
                std::cout << "SHADOW near=" << shadowCamera->Ogre::Frustum::getNearClipDistance() << " far=" << shadowCamera->Ogre::Frustum::getFarClipDistance() << " bias_m=" << biasMetres << "\n";
                if (depthRange <= 0.f || depthRange > 1000.f || biasMetres <= 0.f || biasMetres > 0.1f)
                    throw std::runtime_error("Shadow depth range/bias detaches contact shadows");
                if (shadowCamera->getProjectionMatrix() != shadowProjection)
                    throw std::runtime_error("Shadow precision depends on the viewer's near clip");
            }
            camera->setNearClipDistance(0.08f);
            std::cout << "SHADOW finite depth, centimetre bias, and near-clip independence passed\n";
        }
        // Exercise tree updates, deletion, streaming, and a fresh snapshot.
        world.removeTree(100);
        world.spawnTree(yonder::WorldTree{100, 0, 4, 48, 48});
        world.setCorner(48, 48, 1, yonder::Material::Dirt);
        for (int i = 0; i < 20; ++i) { world.tick(1.f / 60.f); mRoot->renderOneFrame(); }
        world.unloadChunk(1, 1);
        world.tick(1.f / 60.f);
        mRoot->renderOneFrame();
        world.applySnapshot(snapshot);
        world.tick(1.f / 60.f);
        mRoot->renderOneFrame();
    }
private:
    std::string plugins_;
    bool forest_;
    bool retina_;
    // Match ClientApp: the world outlives closeApp() and Ogre::Root.
    yonder::WorldView world_;
};

int main(int argc, char** argv) {
    if (argc < 2 || argc > 3) { std::cerr << "Usage: yonder_render_benchmark <Ogre plugin directory> [--forest|--forest-retina|--slopes|--shadows|--atmosphere|--water|--distant|--trees|--streaming|--resize|--expansion|--mining|--models|--surfaces|--lights]\n"; return 1; }
    try {
        const std::string mode = argc == 3 ? argv[2] : "";
        Benchmark app(argv[1], mode == "--forest" || mode == "--forest-retina", mode == "--forest-retina");
        app.initApp();
        app.run(argc == 3 && std::string(argv[2]) == "--slopes",
                argc == 3 && std::string(argv[2]) == "--shadows",
                argc == 3 && std::string(argv[2]) == "--atmosphere",
                argc == 3 && std::string(argv[2]) == "--water",
                argc == 3 && std::string(argv[2]) == "--distant",
                argc == 3 && std::string(argv[2]) == "--trees",
                argc == 3 && std::string(argv[2]) == "--streaming",
                argc == 3 && std::string(argv[2]) == "--resize",
                argc == 3 && std::string(argv[2]) == "--expansion",
                argc == 3 && std::string(argv[2]) == "--mining",
                argc == 3 && std::string(argv[2]) == "--models",
                argc == 3 && std::string(argv[2]) == "--surfaces",
                argc == 3 && std::string(argv[2]) == "--lights");
        app.closeApp();
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
