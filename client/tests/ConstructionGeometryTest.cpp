#include "ConstructionGeometry.h"
#include <cassert>
using namespace yonder;
static void box(ConstructionMesh& mesh,float x) {
    const uint32_t base=uint32_t(mesh.packed.size()/8);
    for(const auto& p:std::array<std::array<float,3>,8>{{{x,0,0},{x+1,0,0},{x+1,2,0},{x,2,0},
        {x,0,1},{x+1,0,1},{x+1,2,1},{x,2,1}}})
        mesh.packed.insert(mesh.packed.end(),{p[0],p[1],p[2],0,0,1,p[0],p[1]/2});
    for(auto i:{0,3,2,0,2,1,4,5,6,4,6,7,0,4,7,0,7,3,1,2,6,1,6,5,3,7,6,3,6,2,0,1,5,0,5,4})mesh.indices.push_back(base+i);
}
int main() {
    ConstructionMesh source;box(source,0);box(source,2);
    auto raised=source.packed;
    for(size_t i=0;i<raised.size();i+=8)raised[i+1]+=.5f;
    const auto grounded=groundConstructionMesh(raised,source.indices,0,2.5f,-.2f);
    for(size_t i=0;i<grounded.size();i+=8) {
        assert(std::abs(grounded[i+1]-(raised[i+1]==.5f?-.2f:2.5f))<1e-5f);
        assert(grounded[i]==raised[i] && grounded[i+2]==raised[i+2]);
        assert(grounded[i+6]==raised[i+6] && grounded[i+7]==raised[i+7]);
    }
    for(float fraction:{.1f,.25f,.5f,.75f}) {
        const auto result=clipConstructionMesh(source.packed,source.indices,fraction*2);
        assert(!result.indices.empty());
        for(size_t i=0;i<result.packed.size();i+=8) {
            assert(result.packed[i+1]<=fraction*2+1e-6f);
            // UV Y stays at the original height; it is never stretched to 1.
            assert(std::abs(result.packed[i+7]-result.packed[i+1]/2)<1e-6f);
        }
        float capArea=0;
        for(size_t i=0;i<result.indices.size();i+=3) {
            const auto a=&result.packed[result.indices[i]*8],b=&result.packed[result.indices[i+1]*8],c=&result.packed[result.indices[i+2]*8];
            assert(!(std::min({a[0],b[0],c[0]})<1.01f&&std::max({a[0],b[0],c[0]})>1.99f));
            if(a[4]==1&&b[4]==1&&c[4]==1) {
                const float area=((b[2]-a[2])*(c[0]-a[0])-(b[0]-a[0])*(c[2]-a[2]))*.5f;
                assert(area>0);capArea+=area;
            }
        }
        assert(std::abs(capArea-2)<1e-5f); // Both cut posts sealed; gap kept open.
    }
}
