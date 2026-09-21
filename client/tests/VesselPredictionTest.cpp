#include "VesselPrediction.h"
#include <stdexcept>
#include <iostream>
#include <string>
using namespace yonder;
void require(bool b){if(!b) throw std::runtime_error("vessel prediction invariant");}
int main(){
 require(std::string(windDirection(0,-1))=="north");
 require(std::string(windDirection(-1,0))=="east");
 require(std::string(windDirection(0,1))=="south");
 require(std::string(windDirection(1,0))=="west");
 require(std::string(windDirection(-1,-1))=="northeast");
 require(std::string(windDirection(1,-1))=="northwest");
 VesselState v;v.type=189;v.flags=4;v.helm=1;v.capacityKg=3000;v.windX=4;v.yaw=1.5707963f;v.throttle=1;
 require(predictVessel(v,.15f,1,1,true,true).speed==0);
 const auto a=predictVessel(v,.15f,1,1,true),b=predictVessel(v,10,1,1,true);
 require(a.x==b.x && a.y==b.y && a.yaw==b.yaw);require(a.speed>0 && a.yaw>v.yaw);
 v.yaw=-1.5707963f;require(predictVessel(v,.15f,1,0,true).speed==0);
 v.type=187;v.flags=6;require(predictVessel(v,.15f,1,0,false).speed==0);
 v.flags=7;require(predictVessel(v,.15f,1,0,true).speed==0);
 require(!vesselDeckHeight(191,10,0));require(vesselDeckHeight(189,0,-6.8f)==3.2f);
 std::cout<<"Bounded vessel prediction, wind stall, exhaustion and deck clearance passed\n";
}
