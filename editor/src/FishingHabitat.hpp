#pragma once
#include "MapFile.hpp"
#include <algorithm>
#include <queue>
// Same four-neighbour width classifier as yonder_fishing_habitat. Administrative/editor only.
inline std::vector<uint8_t> classifyFishingWater(int w,int h,const std::vector<uint8_t>& wet) {
    const int n=w*h;
    // With no dry land, even a tiny map has no nearby shore to erode against.
    std::vector<int> distance(n,std::max(4,w+h)),q;
    q.reserve(n);
    auto each=[&](int i,auto fn){int x=i%w,y=i/w;
        if(x)fn(i-1);if(x+1<w)fn(i+1);if(y)fn(i-w);if(y+1<h)fn(i+w);};
    for(int i=0;i<n;++i)if(!wet[i]){distance[i]=0;q.push_back(i);}
    for(size_t k=0;k<q.size();++k){int i=q[k];each(i,[&](int j){if(distance[j]>distance[i]+1){distance[j]=distance[i]+1;q.push_back(j);}});}
    std::vector<uint8_t> labels(n,0),seen(n,0);
    for(int i=0;i<n;++i)if(wet[i]&&distance[i]>=4&&!seen[i]){
        q.clear();q.push_back(i);seen[i]=1;bool sea=false;
        for(size_t k=0;k<q.size();++k){int j=q[k];sea|=j%w==0||j%w==w-1||j/w==0||j/w==h-1;
            each(j,[&](int v){if(wet[v]&&distance[v]>=4&&!seen[v]){seen[v]=1;q.push_back(v);}});}
        for(int j:q)labels[j]=sea?3:2;
    }
    q.clear();std::vector<uint8_t> steps(n,0);
    for(int i=0;i<n;++i)if(labels[i])q.push_back(i);
    for(size_t k=0;k<q.size();++k){int i=q[k];if(steps[i]==3)continue;
        each(i,[&](int j){if(wet[j]&&!labels[j]){labels[j]=labels[i];steps[j]=steps[i]+1;q.push_back(j);}});}
    for(int i=0;i<n;++i)if(wet[i]&&!labels[i])labels[i]=1;
    return labels;
}
inline void classifyFishingMap(YMap& map) {
    std::vector<uint8_t> wet(size_t(map.width)*map.height);
    for(int y=0;y<map.height;++y)for(int x=0;x<map.width;++x)
        wet[size_t(y)*map.width+x]=(int64_t(map.at(x,y).height)+map.at(x+1,y).height+map.at(x,y+1).height+map.at(x+1,y+1).height)<0;
    map.fishingHabitat=classifyFishingWater(map.width,map.height,wet);
}
