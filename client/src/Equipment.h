#pragma once
#include "Protocol.h"
#include <algorithm>
namespace yonder {
inline int wearableSlot(ItemType type) { const int id=int(type);return id>=242&&id<292 ? (id-242)%10 : id>=371&&id<391 ? (id-371)%10 : -1; }
inline int wearableFamily(ItemType type) { return int(type)>=371&&int(type)<391 ? (int(type)<381?0:1) : wearableSlot(type)>=0 ? (int(type)-242)/10 : -1; }
inline float wearableProtection(const InvItem& i) {
    const int f=wearableFamily(i.type);if(f<0 || (int(i.type)>=371 && int(i.type)<391))return 0;
    const float rates[]={0,.2f,.35f,.5f,.65f};float metal=1;
    switch(i.material) {case ItemMaterial::Steel:metal=1.3f;break;case ItemMaterial::Copper:metal=.65f;break;case ItemMaterial::Tin:metal=.3f;break;case ItemMaterial::Bronze:metal=.9f;break;case ItemMaterial::Silver:metal=.5f;break;case ItemMaterial::Gold:metal=.35f;break;case ItemMaterial::Lead:metal=.2f;break;default:break;}
    return std::min(.85f,rates[f]*(.5f+.5f*std::clamp(i.quality,1.f,100.f)/100.f)*(1-i.damage/100.f)*metal);
}
}
