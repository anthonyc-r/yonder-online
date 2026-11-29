#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <map>
#include <tuple>
#include <vector>

namespace yonder {
inline bool constructionWall(uint16_t type) { return (type>=73 && type<=85) || (type>=410 && type<=414); }
struct ConstructionMesh {
    std::vector<float> packed; // position, normal, UV: same layout as YMS
    std::vector<uint32_t> indices;
};
// Extend ground-bearing connected pieces, welding UV/normal seams first.
// Tall panels may start above the feet (the timber panel starts at 53 cm).
// Leave small raised details and the upper part of every component unchanged.
inline std::vector<float> groundConstructionMesh(const std::vector<float>& source,
        const std::vector<uint32_t>& indices,float bottom,float height,float ground) {
    auto out=source;
    const size_t count=source.size()/8;
    std::vector<size_t> parent(count);
    for(size_t i=0;i<count;++i)parent[i]=i;
    auto root=[&](size_t i){while(parent[i]!=i){parent[i]=parent[parent[i]];i=parent[i];}return i;};
    std::map<std::tuple<long long,long long,long long>,size_t> welded;
    for(size_t i=0;i<count;++i) {
        const auto key=std::make_tuple(std::llround(source[i*8]*10000),
            std::llround(source[i*8+1]*10000),std::llround(source[i*8+2]*10000));
        auto [it,added]=welded.emplace(key,i);
        if(!added)parent[root(i)]=root(it->second);
    }
    for(size_t i=0;i+2<indices.size();i+=3) {
        parent[root(indices[i+1])]=root(indices[i]);
        parent[root(indices[i+2])]=root(indices[i]);
    }
    std::map<size_t,std::pair<float,float>> bounds;
    for(size_t i=0;i<count;++i) {
        const float y=source[i*8+1];
        auto [it,added]=bounds.emplace(root(i),std::make_pair(y,y));
        it->second.first=std::min(it->second.first,y);it->second.second=std::max(it->second.second,y);
    }
    for(size_t i=0;i<count;++i) {
        const auto [lo,hi]=bounds.at(root(i));
        if(lo>bottom+height*.08f && !(hi-lo>=height*.25f && lo<=bottom+height*.3f))continue;
        const float anchor=std::min(hi,lo+height*.25f);
        if(ground>=lo || anchor-lo<1e-5f || source[i*8+1]>=anchor)continue;
        const float stretch=(anchor-ground)/(anchor-lo);
        out[i*8+1]=anchor+(source[i*8+1]-anchor)*stretch;
        out[i*8+4]/=stretch;
        const float length=std::sqrt(out[i*8+3]*out[i*8+3]+out[i*8+4]*out[i*8+4]+out[i*8+5]*out[i*8+5]);
        if(length>1e-6f)for(int k=3;k<=5;++k)out[i*8+k]/=length;
    }
    return out;
}

// Slice actual triangles, retaining their UVs and lower vertices. The resulting
// mesh is used for rendering, shadows and picking, so the hidden top is absent
// everywhere. Y is model-local; apply placement/yaw after clipping.
inline ConstructionMesh clipConstructionMesh(const std::vector<float>& packed,
        const std::vector<uint32_t>& indices,float height) {
    using Vertex=std::array<float,8>;
    ConstructionMesh out;
    auto read=[&](uint32_t i){Vertex v;std::copy_n(packed.begin()+i*8,8,v.begin());return v;};
    auto append=[&](const Vertex& v){const auto i=uint32_t(out.packed.size()/8);
        out.packed.insert(out.packed.end(),v.begin(),v.end());return i;};
    std::vector<std::pair<Vertex,Vertex>> cuts;
    for(size_t i=0;i+2<indices.size();i+=3) {
        const std::array<Vertex,3> triangle={read(indices[i]),read(indices[i+1]),read(indices[i+2])};
        std::vector<Vertex> polygon;
        auto previous=triangle.back();
        for(const auto& current:triangle) {
            if((previous[1]<=height)!=(current[1]<=height)) {
                const float t=(height-previous[1])/(current[1]-previous[1]);
                Vertex v;for(int k=0;k<8;++k)v[k]=previous[k]+t*(current[k]-previous[k]);
                v[1]=height;polygon.push_back(v);
            }
            if(current[1]<=height)polygon.push_back(current);
            previous=current;
        }
        if(polygon.size()<3)continue;
        const auto base=uint32_t(out.packed.size()/8);
        for(const auto& v:polygon)append(v);
        for(uint32_t j=1;j+1<polygon.size();++j)out.indices.insert(out.indices.end(),{base,base+j,base+j+1});
        const bool sliced=std::any_of(triangle.begin(),triangle.end(),[&](const auto& v){return v[1]>height;});
        if(sliced)for(size_t j=0;j<polygon.size();++j) {
            const auto& a=polygon[j];const auto& b=polygon[(j+1)%polygon.size()];
            if(a[1]==height && b[1]==height && std::hypot(a[0]-b[0],a[2]-b[2])>1e-5f)
                cuts.push_back({a,b});
        }
    }
    // Weld UV/normal seams to trace each closed cut outline. Separate outlines
    // preserve gaps between planks and the two sides of a doorway.
    std::map<std::pair<long long,long long>,unsigned> welded;
    std::vector<Vertex> rim;std::vector<std::vector<unsigned>> neighbours;
    auto weld=[&](const Vertex& v) {
        const auto key=std::make_pair(std::llround(v[0]*10000),std::llround(v[2]*10000));
        auto [it,added]=welded.emplace(key,unsigned(rim.size()));
        if(added){rim.push_back(v);neighbours.emplace_back();}return it->second;
    };
    for(const auto& cut:cuts){const auto a=weld(cut.first),b=weld(cut.second);
        if(a==b)continue;
        if(std::find(neighbours[a].begin(),neighbours[a].end(),b)==neighbours[a].end()) {
            neighbours[a].push_back(b);neighbours[b].push_back(a);
        }
    }
    auto cross=[&](unsigned a,unsigned b,unsigned c) {
        return (rim[b][0]-rim[a][0])*(rim[c][2]-rim[a][2])-(rim[b][2]-rim[a][2])*(rim[c][0]-rim[a][0]);
    };
    std::vector<bool> visited(rim.size());
    for(unsigned start=0;start<rim.size();++start) {
        if(visited[start]||neighbours[start].size()!=2)continue;
        std::vector<unsigned> loop;unsigned current=start,previous=unsigned(-1);
        do {
            if(visited[current]||neighbours[current].size()!=2)break;
            visited[current]=true;loop.push_back(current);
            const auto next=neighbours[current][0]==previous?neighbours[current][1]:neighbours[current][0];
            previous=current;current=next;
        }while(current!=start);
        if(current!=start||loop.size()<3)continue;
        // Clockwise in XZ gives an upward-facing cap. Ear clipping handles
        // concave outlines without filling their notches.
        float area=0;for(size_t j=0;j<loop.size();++j){const auto& a=rim[loop[j]];const auto& b=rim[loop[(j+1)%loop.size()]];area+=a[0]*b[2]-b[0]*a[2];}
        if(area>0)std::reverse(loop.begin(),loop.end());
        while(loop.size()>2) {
            bool removed=false;
            for(size_t j=0;j<loop.size();++j) {
                const auto a=loop[(j+loop.size()-1)%loop.size()],b=loop[j],c=loop[(j+1)%loop.size()];
                const float turn=cross(a,b,c);
                if(std::abs(turn)<1e-7f){loop.erase(loop.begin()+j);removed=true;break;}
                if(turn>0)continue;
                bool inside=false;
                for(const auto p:loop)if(p!=a&&p!=b&&p!=c&&cross(a,b,p)<=1e-7f&&cross(b,c,p)<=1e-7f&&cross(c,a,p)<=1e-7f){inside=true;break;}
                if(inside)continue;
                for(const auto p:{a,b,c}){auto v=rim[p];v[3]=0;v[4]=1;v[5]=0;out.indices.push_back(append(v));}
                loop.erase(loop.begin()+j);removed=true;break;
            }
            if(!removed)break;
        }
    }
    return out;
}
}
