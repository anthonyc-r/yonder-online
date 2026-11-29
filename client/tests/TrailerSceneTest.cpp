#include "TrailerScene.h"
#include <cmath>
#include <iostream>
#include <stdexcept>
#include <chrono>
#include <thread>

void require(bool condition,const char* message) {
    if(!condition)throw std::runtime_error(message);
}
int main() {
    try {
        yonder::WorldView world;world.init();
        for(const std::string shot:{"forest-walk","wilderness","town-walk","harbour","sailing","distant-shore"}) {
            yonder::TrailerScene trailer;trailer.load(world,shot);
            require(world.loadedChunkCount()==64,"Trailer terrain is incomplete");
            require(world.standY(75.5f,75)>2.9f,"Town path is underwater");
            require(world.terrainY(211,169)>5,"Destination island is missing");
            require(world.terrainY(63,244)>140,"Mountain skyline is missing");
            require(world.terrainY(30,50)>world.terrainY(40,50)+5,"Walking route has no surrounding hills");
            yonder::graphics::Camera camera;
            for(double time:{0.,6.,12.}) {
                trailer.pose(world,camera,time,12);
                require(std::isfinite(camera.yaw) && std::isfinite(camera.pitch),"Invalid camera orientation");
                require(camera.position.y>world.waterMetres(),"Camera is underwater");
                if(shot=="forest-walk" || shot=="town-walk") {
                    const auto x=float(camera.position.x/4),y=float(-camera.position.z/4);
                    require(std::abs(camera.position.y-world.standY(x,y)-1.62)<.001,"Walking camera lost ground clearance");
                }
                if(shot=="distant-shore") {
                    const float x=178+float(time/12)*9.6f,y=164+float(time/12)*1.05f;
                    require(world.terrainY(x,y)<-1,"Ship route runs aground");
                }
            }
            yonder::graphics::Scene scene;
            yonder::graphics::Draw avatar;avatar.object=900001;avatar.reflectionOnly=true;scene.draws.push_back(avatar);
            trailer.append(scene);
            require(scene.draws.size()==30,"Town roofs are incomplete");
            require(scene.draws[0].reflectionOnly==(shot!="wilderness"),"Tracking shot hides its traveller");
            if(shot=="town-walk") {
                while(!world.assetsReady()) {world.tick(0,0);std::this_thread::sleep_for(std::chrono::milliseconds(10));}
                for(int n=0;n<64;++n)world.tick(0,0);
                auto rendered=world.extract(camera);
                unsigned perimeterDraws=0;
                for(const auto& d:rendered.draws)if(d.object>=10004 && d.object<=10011) {
                    ++perimeterDraws;
                    require(!d.mesh->indices.empty(),"House has an empty wall mesh");
                    require(d.mesh->vertices.size()>100,"House still uses loading placeholders");
                }
                require(perimeterDraws==9,"House is missing perimeter panels or a doorway frame");
                const auto back=world.pick({{290,4.4,-293},{0,0,1}},72.5f,72);
                require(back.id==10006,"House back wall does not close its footprint");
                const auto side=world.pick({{300,4.4,-282},{-1,0,0}},74,70.5f);
                require(side.id==10009,"House side wall does not close its footprint");
            }
        }
        require(!yonder::TrailerScene::validShot("typo"),"Unknown shot accepted");
        world.shutdown();std::cout<<"Trailer paths and scenery passed\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
