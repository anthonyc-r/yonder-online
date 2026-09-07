#include "YmsLoader.h"

#include <OgreMeshManager.h>
#include <OgreSkeletonManager.h>
#include <OgreHardwareBufferManager.h>
#include <OgreMaterialManager.h>
#include <OgreTextureManager.h>
#include <OgreImage.h>
#include <OgreDataStream.h>
#include <OgreResourceGroupManager.h>
#include <OgreLogManager.h>

#include <cstring>
#include <vector>
#include <stdexcept>

namespace yonder {
namespace {

struct Reader {
    const uint8_t* p = nullptr;
    const uint8_t* end = nullptr;

    explicit Reader(const Ogre::DataStreamPtr& s) {
        buf_.resize(s->size());
        s->read(buf_.data(), buf_.size());
        p = buf_.data();
        end = p + buf_.size();
    }

    void check(size_t n) const {
        if (p + n > end) throw std::runtime_error("truncated yms");
    }
    template <typename T>
    T rd() {
        check(sizeof(T));
        T v;
        std::memcpy(&v, p, sizeof(T));
        p += sizeof(T);
        return v;
    }
    uint32_t u32() { return rd<uint32_t>(); }
    uint16_t u16() { return rd<uint16_t>(); }
    int16_t i16() { return rd<int16_t>(); }
    float f32() { return rd<float>(); }
    void bytes(void* dst, size_t n) {
        check(n);
        std::memcpy(dst, p, n);
        p += n;
    }
    std::string str32() {
        char n[32];
        bytes(n, 32);
        n[31] = 0;
        return std::string(n);
    }

    std::vector<uint8_t> buf_;
};

Ogre::Quaternion quatXyzw(float x, float y, float z, float w) {
    return {w, x, y, z};
}

} // namespace

bool loadYmsMesh(const std::string& resourceName, const std::string& meshName, YmsCpuMesh* cpu,
                 const std::string& textureOverride) {
    auto& mm = Ogre::MeshManager::getSingleton();
    const bool exists = mm.resourceExists(meshName);
    if (exists && !cpu) return true;
    try {
        auto stream = Ogre::ResourceGroupManager::getSingleton().openResource(
            resourceName, Ogre::RGN_DEFAULT);
        Reader r(stream);
        char magic[4];
        r.bytes(magic, 4);
        if (std::memcmp(magic, "YMS1", 4) != 0)
            throw std::runtime_error("bad magic");
        const uint32_t flags = r.u32();
        const uint32_t vcount = r.u32();
        const uint32_t icount = r.u32();
        const uint32_t nBones = r.u32();
        const uint32_t nAnims = r.u32();
        const uint32_t texLen = r.u32();
        if (vcount == 0 || icount == 0)
            throw std::runtime_error("empty mesh");

        #pragma pack(push, 1)
        struct Vert {
            float p[3], n[3], uv[2];
            uint8_t j[4];
            float w[4];
        };
        #pragma pack(pop)
        std::vector<Vert> verts(vcount);
        r.bytes(verts.data(), vcount * sizeof(Vert));
        std::vector<uint32_t> idx(icount);
        r.bytes(idx.data(), icount * sizeof(uint32_t));
        if (cpu) {
            cpu->packed.resize(size_t(vcount) * 8);
            cpu->joints.resize(size_t(vcount) * 4);
            cpu->weights.resize(size_t(vcount) * 4);
            for (uint32_t i = 0; i < vcount; ++i) {
                cpu->packed[i * 8 + 0] = verts[i].p[0];
                cpu->packed[i * 8 + 1] = verts[i].p[1];
                cpu->packed[i * 8 + 2] = verts[i].p[2];
                cpu->packed[i * 8 + 3] = verts[i].n[0];
                cpu->packed[i * 8 + 4] = verts[i].n[1];
                cpu->packed[i * 8 + 5] = verts[i].n[2];
                cpu->packed[i * 8 + 6] = verts[i].uv[0];
                cpu->packed[i * 8 + 7] = verts[i].uv[1];
                for (int k = 0; k < 4; ++k) {
                    cpu->joints[i * 4 + k] = verts[i].j[k];
                    cpu->weights[i * 4 + k] = verts[i].w[k];
                }
            }
            cpu->indices = idx;
        }
        if (exists) return true;

        struct BoneDef {
            std::string name;
            int16_t parent = -1;
            Ogre::Vector3 t{0, 0, 0};
            Ogre::Quaternion q = Ogre::Quaternion::IDENTITY;
            Ogre::Vector3 s{1, 1, 1};
        };
        std::vector<BoneDef> bones(nBones);
        for (auto& b : bones) {
            b.name = r.str32();
            b.parent = r.i16();
            r.u16();
            b.t = {r.f32(), r.f32(), r.f32()};
            float qx = r.f32(), qy = r.f32(), qz = r.f32(), qw = r.f32();
            b.q = quatXyzw(qx, qy, qz, qw);
            b.s = {r.f32(), r.f32(), r.f32()};
        }

        struct Key {
            float t;
            Ogre::Vector3 pos;
            Ogre::Quaternion rot;
            Ogre::Vector3 scl;
        };
        struct Track {
            uint16_t bone = 0;
            std::vector<Key> keys;
        };
        struct AnimDef {
            std::string name;
            float duration = 0;
            std::vector<Track> tracks;
        };
        std::vector<AnimDef> anims(nAnims);
        for (auto& a : anims) {
            a.name = r.str32();
            a.duration = r.f32();
            const uint32_t nt = r.u32();
            a.tracks.resize(nt);
            for (auto& tr : a.tracks) {
                tr.bone = r.u16();
                r.u16();
                const uint32_t nk = r.u32();
                tr.keys.resize(nk);
                for (auto& k : tr.keys) {
                    k.t = r.f32();
                    k.pos = {r.f32(), r.f32(), r.f32()};
                    float qx = r.f32(), qy = r.f32(), qz = r.f32(), qw = r.f32();
                    k.rot = quatXyzw(qx, qy, qz, qw);
                    k.scl = {r.f32(), r.f32(), r.f32()};
                }
            }
        }

        std::vector<uint8_t> tex(texLen);
        if (texLen) r.bytes(tex.data(), texLen);

        const std::string matName = meshName + "Mat";
        auto& mats = Ogre::MaterialManager::getSingleton();
        if (!mats.resourceExists(matName)) {
            auto mat = mats.create(matName, Ogre::RGN_DEFAULT);
            auto* pass = mat->getTechnique(0)->getPass(0);
            pass->setLightingEnabled(true);
            pass->setDiffuse(1, 1, 1, 1);
            pass->setAmbient(0.55f, 0.55f, 0.55f);
            if (texLen) {
                const std::string texName = meshName + "Tex";
                Ogre::MemoryDataStream* mem = new Ogre::MemoryDataStream(
                    tex.data(), tex.size(), false, true);
                Ogre::DataStreamPtr ds(mem);
                const char* fmt = "jpg";
                if (texLen >= 8 && tex[0] == 0x89 && tex[1] == 'P' &&
                    tex[2] == 'N' && tex[3] == 'G')
                    fmt = "png";
                else if (texLen >= 2 && tex[0] == 0xFF && tex[1] == 0xD8)
                    fmt = "jpg";
                Ogre::Image img;
                img.load(ds, fmt);
                Ogre::TextureManager::getSingleton().loadImage(texName, Ogre::RGN_DEFAULT, img,
                    Ogre::TEX_TYPE_2D, Ogre::MIP_DEFAULT, 1.0f, false, Ogre::PF_UNKNOWN, true);
                pass->createTextureUnitState(texName);
            } else if (!textureOverride.empty()) {
                pass->createTextureUnitState(textureOverride);
            }
        }

        Ogre::SkeletonPtr skel;
        if (nBones) {
            const std::string skelName = meshName + ".skeleton";
            skel = Ogre::SkeletonManager::getSingleton().create(skelName, Ogre::RGN_DEFAULT, true);
            std::vector<Ogre::Bone*> bonePtrs(nBones, nullptr);
            for (uint32_t i = 0; i < nBones; ++i)
                bonePtrs[i] = skel->createBone(bones[i].name, uint16_t(i));
            for (uint32_t i = 0; i < nBones; ++i) {
                if (bones[i].parent >= 0)
                    bonePtrs[uint32_t(bones[i].parent)]->addChild(bonePtrs[i]);
                bonePtrs[i]->setPosition(bones[i].t);
                bonePtrs[i]->setOrientation(bones[i].q);
                bonePtrs[i]->setScale(bones[i].s);
            }
            skel->setBindingPose();
            for (const auto& a : anims) {
                auto* anim = skel->createAnimation(a.name, a.duration);
                for (const auto& tr : a.tracks) {
                    if (tr.bone >= nBones) continue;
                    auto* track = anim->createNodeTrack(tr.bone, bonePtrs[tr.bone]);
                    for (const auto& k : tr.keys) {
                        auto* kf = track->createNodeKeyFrame(k.t);
                        kf->setTranslate(k.pos);
                        kf->setRotation(k.rot);
                        kf->setScale(k.scl);
                    }
                }
            }
        }

        auto mesh = mm.createManual(meshName, Ogre::RGN_DEFAULT);
        mesh->sharedVertexData = new Ogre::VertexData();
        auto* vd = mesh->sharedVertexData;
        vd->vertexCount = vcount;
        size_t offset = 0;
        vd->vertexDeclaration->addElement(0, offset, Ogre::VET_FLOAT3, Ogre::VES_POSITION);
        offset += 12;
        vd->vertexDeclaration->addElement(0, offset, Ogre::VET_FLOAT3, Ogre::VES_NORMAL);
        offset += 12;
        vd->vertexDeclaration->addElement(0, offset, Ogre::VET_FLOAT2, Ogre::VES_TEXTURE_COORDINATES, 0);
        offset += 8;
        std::vector<float> packed(vcount * 8);
        Ogre::AxisAlignedBox aabb;
        for (uint32_t i = 0; i < vcount; ++i) {
            packed[i * 8 + 0] = verts[i].p[0];
            packed[i * 8 + 1] = verts[i].p[1];
            packed[i * 8 + 2] = verts[i].p[2];
            packed[i * 8 + 3] = verts[i].n[0];
            packed[i * 8 + 4] = verts[i].n[1];
            packed[i * 8 + 5] = verts[i].n[2];
            packed[i * 8 + 6] = verts[i].uv[0];
            packed[i * 8 + 7] = verts[i].uv[1];
            aabb.merge(Ogre::Vector3(verts[i].p[0], verts[i].p[1], verts[i].p[2]));
        }
        auto vbuf = Ogre::HardwareBufferManager::getSingleton().createVertexBuffer(
            offset, vcount, Ogre::HBU_GPU_ONLY);
        vbuf->writeData(0, vbuf->getSizeInBytes(), packed.data(), true);
        vd->vertexBufferBinding->setBinding(0, vbuf);

        auto* sub = mesh->createSubMesh();
        sub->useSharedVertices = true;
        sub->setMaterialName(matName);
        sub->indexData->indexCount = icount;
        sub->indexData->indexStart = 0;
        const bool idx16 = vcount < 65536;
        auto ibuf = Ogre::HardwareBufferManager::getSingleton().createIndexBuffer(
            idx16 ? Ogre::HardwareIndexBuffer::IT_16BIT : Ogre::HardwareIndexBuffer::IT_32BIT,
            icount, Ogre::HBU_GPU_ONLY);
        if (idx16) {
            std::vector<uint16_t> small(icount);
            for (uint32_t i = 0; i < icount; ++i) small[i] = uint16_t(idx[i]);
            ibuf->writeData(0, ibuf->getSizeInBytes(), small.data(), true);
        } else {
            ibuf->writeData(0, ibuf->getSizeInBytes(), idx.data(), true);
        }
        sub->indexData->indexBuffer = ibuf;

        if (skel) {
            mesh->_notifySkeleton(skel);
            for (uint32_t i = 0; i < vcount; ++i) {
                for (int k = 0; k < 4; ++k) {
                    if (verts[i].w[k] <= 1e-4f) continue;
                    mesh->addBoneAssignment({i, verts[i].j[k], verts[i].w[k]});
                }
            }
            mesh->_compileBoneAssignments();
        }
        mesh->_setBounds(aabb, false);
        mesh->_setBoundingSphereRadius(aabb.getHalfSize().length() * 1.25f);
        mesh->load();
        (void)flags;
        return true;
    } catch (const Ogre::Exception& e) {
        Ogre::LogManager::getSingleton().logWarning(
            "YMS load failed for " + resourceName + ": " + e.getDescription());
        return false;
    } catch (const std::exception& e) {
        Ogre::LogManager::getSingleton().logWarning(
            "YMS load failed for " + resourceName + ": " + e.what());
        return false;
    }
}

} // namespace yonder
