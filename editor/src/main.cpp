#include "Generate.hpp"
#include "Height.hpp"
#include "MapFile.hpp"
#include "FishingHabitat.hpp"
#include "LargeGenerate.hpp"
#include "LargeMapFile.hpp"
#include "CompactMapFile.hpp"
#include "HistoryTerrain.hpp"

#include "imgui.h"
#include "imgui_impl_sdl2.h"
#include "imgui_impl_sdlrenderer2.h"

#include <SDL.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <stdexcept>
#include <unordered_set>
#include <vector>
#include <future>
#include <fstream>
#include <chrono>

namespace {

constexpr int kUndoLimit = 16;

enum class Tool {
    Raise,
    Lower,
    SetHeight,
    Smooth,
    Flatten,
    Paint,
    Spawn,
    Habitat
};

const auto kMatNames = [] { std::array<const char*,yonder::terrainMaterialCount> names{};
    for(size_t i=0;i<names.size();++i) names[i]=yonder::terrainTraits[i].name;
    return names; }();
struct Rgb { uint8_t r,g,b; };
const auto kMatColor = [] { std::array<Rgb,yonder::terrainMaterialCount> colors{};
    for(size_t i=0;i<colors.size();++i) { const auto c=yonder::terrainTraits[i].color; colors[i]={c[0],c[1],c[2]}; }
    return colors; }();

struct Snapshot { YMap map; uint16_t worldW=0,worldH=0; GenParams generatedParams; bool readOnly=false; };

struct Editor {
    YMap map;
    GenParams gen;
    GenParams generatedParams;
    HistoryParams historyParams;
    unsigned automaticHistoryTarget=0; // Cached for the current terrain.
    bool showHistory=true;
    char historyPath[1024]="server/priv/history/yonder.yhistory";
    bool readOnly=false;
    Tool tool = Tool::Raise;
    float radius = 4.0f;
    float strength = 0.6f;
    int targetHeight = 200;
    int paintMat = 0;
    bool showMaterial = true;
    bool showWater = true;
    bool showHabitat = false;
    int ecologyOverlay = 0;
    int paintHabitat = 1;
    float zoom = 1.5f;
    ImVec2 pan{0, 0};
    std::deque<Snapshot> undo;
    std::deque<Snapshot> redo;
    bool strokeActive = false;
    int32_t flattenH = 600;
    char path[1024] = "";
    char status[512] = "New map. Generate or paint, then save.";
    int newW = 512;
    int newH = 512;
    SDL_Texture *tex = nullptr;
    int texW = 0;
    int texH = 0;
    bool dirtyTex = true;
    bool dirty = false;
    bool fitPending = true;
    uint16_t worldW=0,worldH=0; // Nonzero: bounded preview of a large world.
    LargeMapProgress exportProgress;
    std::future<LargeMapResult> exportJob;
    std::future<YMap> previewJob;
    bool busy() const {return exportJob.valid() || previewJob.valid();}
};

Rgb heightColor(int32_t h) {
    const float m = heightToM(h);
    float t = 0.0f;
    if (m < 0.0f) {
        t = 0.0f;
    } else if (m < 80.0f) {
        t = 0.15f + 0.25f * (m / 80.0f);
    } else if (m < 600.0f) {
        t = 0.40f + 0.25f * ((m - 80.0f) / 520.0f);
    } else if (m < 2000.0f) {
        t = 0.65f + 0.20f * ((m - 600.0f) / 1400.0f);
    } else {
        t = 0.85f + 0.15f * std::clamp((m - 2000.0f) / 4000.0f, 0.0f, 1.0f);
    }
    Rgb c;
    if (t < 0.35f) {
        const float u = t / 0.35f;
        c.r = uint8_t(20 + 40 * u);
        c.g = uint8_t(80 + 80 * u);
        c.b = uint8_t(40 + 20 * u);
    } else if (t < 0.7f) {
        const float u = (t - 0.35f) / 0.35f;
        c.r = uint8_t(60 + 100 * u);
        c.g = uint8_t(160 - 70 * u);
        c.b = uint8_t(60 - 20 * u);
    } else {
        const float u = (t - 0.7f) / 0.3f;
        c.r = uint8_t(160 + 70 * u);
        c.g = uint8_t(90 + 130 * u);
        c.b = uint8_t(40 + 180 * u);
    }
    return c;
}

Rgb mix(Rgb a, Rgb b, float t) {
    return Rgb{
        uint8_t(a.r + (int(b.r) - int(a.r)) * t),
        uint8_t(a.g + (int(b.g) - int(a.g)) * t),
        uint8_t(a.b + (int(b.b) - int(a.b)) * t),
    };
}

std::string findDefaultPath() {
    const char *cands[] = {
        "server/priv/maps/default.ymap",
        "../server/priv/maps/default.ymap",
        "../../server/priv/maps/default.ymap",
        "../priv/maps/default.ymap",
    };
    for (const char *c : cands) {
        SDL_RWops *rw = SDL_RWFromFile(c, "rb");
        if (rw) {
            SDL_RWclose(rw);
            return c;
        }
    }
    return "server/priv/maps/default.ymap";
}

void setStatus(Editor &ed, const char *msg) {
    std::snprintf(ed.status, sizeof(ed.status), "%s", msg);
}

void fitMap(Editor &ed, ImVec2 avail) {
    if (ed.texW < 1 || ed.texH < 1 || avail.x < 1.0f || avail.y < 1.0f) {
        return;
    }
    const float zx = avail.x / float(ed.texW);
    const float zy = avail.y / float(ed.texH);
    ed.zoom = std::max(0.05f, std::min(zx, zy) * 0.96f);
    ed.pan.x = (avail.x - float(ed.texW) * ed.zoom) * 0.5f;
    ed.pan.y = (avail.y - float(ed.texH) * ed.zoom) * 0.5f;
    ed.fitPending = false;
}

void pushUndo(Editor &ed) {
    ed.automaticHistoryTarget=0;
    Snapshot s;
    s.map = ed.map;
    s.worldW=ed.worldW;s.worldH=ed.worldH;
    s.generatedParams=ed.generatedParams;s.readOnly=ed.readOnly;
    ed.undo.push_back(std::move(s));
    if (int(ed.undo.size()) > kUndoLimit) {
        ed.undo.pop_front();
    }
    ed.redo.clear();
}

void restore(Editor &ed, const Snapshot &s) {
    ed.automaticHistoryTarget=0;
    ed.fitPending |= ed.map.width!=s.map.width || ed.map.height!=s.map.height;
    ed.map = s.map;
    ed.worldW=s.worldW;ed.worldH=s.worldH;
    ed.generatedParams=s.generatedParams;ed.readOnly=s.readOnly;
    ed.dirtyTex = true;
    ed.dirty = true;
}

void doUndo(Editor &ed) {
    if (ed.undo.empty()) {
        return;
    }
    Snapshot cur;
    cur.map = ed.map;
    cur.worldW=ed.worldW;cur.worldH=ed.worldH;
    cur.generatedParams=ed.generatedParams;cur.readOnly=ed.readOnly;
    ed.redo.push_back(std::move(cur));
    restore(ed, ed.undo.back());
    ed.undo.pop_back();
}

void doRedo(Editor &ed) {
    if (ed.redo.empty()) {
        return;
    }
    Snapshot cur;
    cur.map = ed.map;
    cur.worldW=ed.worldW;cur.worldH=ed.worldH;
    cur.generatedParams=ed.generatedParams;cur.readOnly=ed.readOnly;
    ed.undo.push_back(std::move(cur));
    restore(ed, ed.redo.back());
    ed.redo.pop_back();
}

void constrain(Corner &c) {
    if (yonder::exposedTerrainRock(c.material)) {
        c.rock = c.height;
    } else if (c.rock > c.height) {
        c.rock = c.height;
    }
    c.height = clampH(c.height);
    c.rock = clampH(c.rock);
}

void applyBrush(Editor &ed, int cx, int cy) {
    const int r = int(std::ceil(ed.radius));
    const int cw = ed.map.cornerW();
    const int ch = ed.map.cornerH();
    for (int y = std::max(0, cy - r); y <= std::min(ch - 1, cy + r); ++y) {
        for (int x = std::max(0, cx - r); x <= std::min(cw - 1, cx + r); ++x) {
            const float dx = float(x - cx);
            const float dy = float(y - cy);
            const float dist = std::sqrt(dx * dx + dy * dy);
            if (dist > ed.radius) {
                continue;
            }
            float w = 1.0f - dist / std::max(0.001f, ed.radius);
            w = w * w * (3.0f - 2.0f * w);
            w *= ed.strength;
            Corner &c = ed.map.at(x, y);
            switch (ed.tool) {
            case Tool::Raise: {
                const int dh = std::max(0, int(std::lround(w)));
                c.height = clampH(int(c.height) + dh);
                constrain(c);
                break;
            }
            case Tool::Lower: {
                const int dh = std::max(0, int(std::lround(w)));
                c.height = clampH(std::max(int(c.rock), int(c.height) - dh));
                constrain(c);
                break;
            }
            case Tool::SetHeight: {
                c.height = int32_t(std::lround(float(c.height) + (float(ed.targetHeight) - float(c.height)) * w));
                if (c.height < c.rock) {
                    c.height = c.rock;
                }
                constrain(c);
                break;
            }
            case Tool::Flatten: {
                c.height = int32_t(std::lround(float(c.height) + (float(ed.flattenH) - float(c.height)) * w));
                if (c.height < c.rock) {
                    c.height = c.rock;
                }
                constrain(c);
                break;
            }
            case Tool::Smooth: {
                int sum = 0, n = 0;
                for (int oy = -1; oy <= 1; ++oy) {
                    for (int ox = -1; ox <= 1; ++ox) {
                        const int nx = x + ox, ny = y + oy;
                        if (nx >= 0 && ny >= 0 && nx < cw && ny < ch) {
                            sum += ed.map.at(nx, ny).height;
                            ++n;
                        }
                    }
                }
                const int avg = sum / std::max(1, n);
                c.height = int32_t(std::lround(float(c.height) + (float(avg) - float(c.height)) * w));
                if (c.height < c.rock) {
                    c.height = c.rock;
                }
                constrain(c);
                break;
            }
            case Tool::Paint: {
                if (w > 0.15f) {
                    ymapPaintSurface(ed.map,x,y,uint8_t(ed.paintMat));
                    if (yonder::exposedTerrainRock(ed.paintMat)) {
                        c.rock = c.height;
                    }
                    constrain(c);
                }
                break;
            }
            case Tool::Habitat:
                if(x<ed.map.width && y<ed.map.height && w>.15f){
                    if(ed.map.fishingHabitat.empty())ed.map.fishingHabitat.resize(size_t(ed.map.width)*ed.map.height);
                    ed.map.fishingHabitat[size_t(y)*ed.map.width+x]=uint8_t(ed.paintHabitat);
                }
                break;
            case Tool::Spawn:
                break;
            }
        }
    }
    ed.dirtyTex = true;
    ed.dirty = true;
}

void rebuildTexture(Editor &ed, SDL_Renderer *ren) {
    const int w = ed.map.cornerW();
    const int h = ed.map.cornerH();
    if (!ed.tex || ed.texW != w || ed.texH != h) {
        if (ed.tex) {
            SDL_DestroyTexture(ed.tex);
        }
        ed.tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_RGBA32, SDL_TEXTUREACCESS_STREAMING, w, h);
        ed.texW = w;
        ed.texH = h;
    }
    void *pixels = nullptr;
    int pitch = 0;
    if (SDL_LockTexture(ed.tex, nullptr, &pixels, &pitch) != 0) {
        return;
    }
    auto *dst = static_cast<uint8_t *>(pixels);
    for (int y = 0; y < h; ++y) {
        const int srcY = h - 1 - y;
        auto *row = reinterpret_cast<uint32_t *>(dst + y * pitch);
        for (int x = 0; x < w; ++x) {
            const Corner &c = ed.map.at(x, srcY);
            Rgb col = heightColor(c.height);
            if (ed.showMaterial) {
                col = mix(col, kMatColor[c.material], 0.45f);
            }
            if (ed.showWater && c.height < kWaterH) {
                col = mix(col, Rgb{30, 90, 180}, 0.45f);
            }
            if(ed.showHabitat && !ed.map.fishingHabitat.empty() && x<ed.map.width && srcY<ed.map.height){
                const Rgb colors[]={{90,90,90},{40,210,150},{70,140,240},{50,65,150}};
                col=mix(col,colors[ed.map.fishingHabitat[size_t(srcY)*ed.map.width+x]],.65f);
            }
            if(ed.ecologyOverlay && ed.map.ecology && x<ed.map.width && srcY<ed.map.height) {
                const auto *b=ed.map.ecology->tiles.data()+(size_t(srcY)*ed.map.width+x)*9;
                switch(ed.ecologyOverlay) {
                    case 1:col=kMatColor[b[8]&31];break;
                    case 2:col={uint8_t(255-b[2]),b[2],220};break;
                    case 3:col={b[3],b[3],b[3]};break;
                    case 4:col={b[4],b[4],uint8_t(255-b[4])};break;
                    case 5:col=kMatColor[b[1]];break;
                    case 6:col={uint8_t(255-b[7]),b[7],40};break;
                    case 7:col=(b[6]&2)?Rgb{0,255,255}:Rgb{40,40,40};break;
                }
            }
            row[x] = uint32_t(col.r) | (uint32_t(col.g) << 8) | (uint32_t(col.b) << 16) | 0xff000000u;
        }
    }
    SDL_UnlockTexture(ed.tex);
    ed.dirtyTex = false;
}

void newMap(Editor &ed, int w, int h) {
    w = std::clamp(w, 1, int(kLargeMapMaxSize));
    h = std::clamp(h, 1, int(kLargeMapMaxSize));
    ed.newW=w;ed.newH=h;
    if(w>4000 || h>4000) {
        // Regional source grids are large. Keep the current generation and its
        // history steps available to undo, but release older source grids first.
        ed.undo.erase(std::remove_if(ed.undo.begin(),ed.undo.end(),[&](const Snapshot &s) {
            return s.map.largeTerrain && s.map.largeTerrain!=ed.map.largeTerrain;
        }),ed.undo.end());
    }
    pushUndo(ed);
    ed.worldW=w>2048||h>2048 ? uint16_t(w):0;
    ed.worldH=ed.worldW ? uint16_t(h):0;
    const auto params=ed.gen;const bool large=ed.worldW!=0;
    ed.generatedParams=params;ed.readOnly=false;
    ed.previewJob=std::async(std::launch::async,[w,h,params,large] {
        if(large)return generateLargePreview(uint16_t(w),uint16_t(h),params);
        YMap map;map.resize(uint16_t(w),uint16_t(h));generateMap(map,params);return map;
    });
    setStatus(ed, "Generating preview...");
}

bool loadPath(Editor &ed) {
    YMap loaded;
    uint16_t worldW=0,worldH=0;
    std::string err = ymapLoad(ed.path, loaded);
    if(err=="Large map: open its overview in the editor") {
        std::ifstream file(ed.path,std::ios::binary);char header[6]{};file.read(header,6);
        err=header[4]==6 ? ymapLoadCompactPreview(ed.path,loaded,worldW,worldH)
                        : ymapLoadLargePreview(ed.path,loaded,worldW,worldH);
    }
    if (!err.empty()) {
        setStatus(ed, err.c_str());
        return false;
    }
    pushUndo(ed);
    ed.map = std::move(loaded);
    ed.worldW=worldW;ed.worldH=worldH;ed.readOnly=worldW!=0;
    ed.newW=worldW?worldW:ed.map.width;ed.newH=worldH?worldH:ed.map.height;
    ed.dirtyTex = true;
    ed.dirty = false;
    ed.fitPending = true;
    setStatus(ed,ed.readOnly?"Opened full map overview. Generate a new preview to create another world.":"Loaded.");
    return true;
}

void savePath(Editor &ed) {
    if(ed.worldW) {
        ed.exportProgress.rows=0;ed.exportProgress.cancel=false;
        const std::string path=ed.path;const auto preview=ed.map;const auto params=ed.generatedParams;
        const auto w=ed.worldW,h=ed.worldH;
        ed.exportJob=std::async(std::launch::async,[path,preview,params,w,h,&ed] {
            return exportLargeMap(path,w,h,preview,params,&ed.exportProgress);
        });
        setStatus(ed,"Exporting full-detail map...");return;
    }
    ymapClampSpawn(ed.map);
    const std::string err = ymapSave(ed.path, ed.map);
    if (!err.empty()) {
        setStatus(ed, err.c_str());
        return;
    }
    ed.dirty = false;
    setStatus(ed, "Saved.");
}

void createHistory(Editor &ed,bool fromAsset) {
    if(ed.busy() || ed.readOnly || (ed.map.history && !canClearMapHistory(ed.map)))return;
    pushUndo(ed);
    auto map=ed.map;const auto terrain=ed.generatedParams;const auto history=ed.historyParams;
    const auto w=ed.worldW,h=ed.worldH;const std::string path=ed.historyPath;
    ed.previewJob=std::async(std::launch::async,[map,terrain,history,w,h,path,fromAsset]() mutable {
        if(map.history)clearMapHistory(map);
        if(fromAsset) {
            auto saved=loadHistoryAsset(path,w?w:map.width,h?h:map.height);
            if(w)applyLargeHistory(map,w,h,terrain,saved);else applyMapHistory(map,saved);
        } else if(w)generateLargeHistory(map,w,h,terrain,history);
        else generateMapHistory(map,history);
        return map;
    });
    setStatus(ed,fromAsset?"Loading fixed history asset...":"Simulating 2,000 years and placing historical sites...");
}

void clearHistory(Editor &ed) {
    if(ed.busy() || ed.readOnly || !canClearMapHistory(ed.map))return;
    try {
        auto restored=ed.map;
        clearMapHistory(restored);
        pushUndo(ed);
        ed.map=std::move(restored);
        ed.dirty=ed.dirtyTex=true;
        setStatus(ed,"History cleared. Original terrain and trees restored; ready to generate again.");
    }catch(const std::exception &e){setStatus(ed,e.what());}
}

void drawUi(Editor &ed, SDL_Renderer *ren) {
    if(ed.previewJob.valid() && ed.previewJob.wait_for(std::chrono::seconds(0))==std::future_status::ready) {
        try {ed.map=ed.previewJob.get();ed.automaticHistoryTarget=0;ed.dirtyTex=ed.dirty=ed.fitPending=true;
            if(ed.map.history)std::snprintf(ed.status,sizeof(ed.status),"History ready: %zu sites, %zu events, %zu named relics. Clear or regenerate to revise it.",ed.map.history->sites.size(),ed.map.history->events.size(),ed.map.history->relics.size());
            else setStatus(ed,ed.worldW?"Large-world preview ready. Save exports full 4 m tiles.":"Generated map.");
        }catch(const std::exception &e){setStatus(ed,e.what());doUndo(ed);}
    }
    if(ed.exportJob.valid() && ed.exportJob.wait_for(std::chrono::seconds(0))==std::future_status::ready) {
        const auto result=ed.exportJob.get();
        if(!result.error.empty())setStatus(ed,result.error.c_str());
        else {ed.dirty=false;std::snprintf(ed.status,sizeof(ed.status),"Saved %.2f GB, %u trees. %s",double(result.bytes)/1e9,result.trees,result.essentials?"Spawn resources verified.":"Spawn resources incomplete; adjust settings.");}
    }
    if (ed.dirtyTex) {
        rebuildTexture(ed, ren);
    }

    ImGui::SetNextWindowPos(ImVec2(8, 8), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(340, 520), ImGuiCond_FirstUseEver);
    ImGui::Begin("Tools");
    ImGui::BeginDisabled(ed.busy());
    ImGui::InputText("Path", ed.path, sizeof(ed.path));
    if (ImGui::Button("Open")) {
        loadPath(ed);
    }
    ImGui::SameLine();
    ImGui::BeginDisabled(ed.readOnly);
    if (ImGui::Button(ed.worldW?"Export full map":"Save")) {
        savePath(ed);
    }
    ImGui::EndDisabled();
    ImGui::SameLine();
    if (ImGui::Button("Undo")) {
        doUndo(ed);
    }
    ImGui::SameLine();
    if (ImGui::Button("Redo")) {
        doRedo(ed);
    }
    ImGui::Separator();
    ImGui::InputInt("Width", &ed.newW);
    ImGui::InputInt("Height", &ed.newH);
    ImGui::Text("%.2f x %.2f km (4 m tiles)",ed.newW*.004,ed.newH*.004);
    if(ImGui::Button("128 km square"))ed.newW=ed.newH=32000;
    if(ed.newW>2048||ed.newH>2048)ImGui::TextWrapped("Large worlds use a bounded preview. Export writes full-detail tiles in the background.");
    if (ImGui::Button("New map")) {
        newMap(ed, ed.newW, ed.newH);
    }
    ImGui::EndDisabled();
    if(ed.exportJob.valid()) {
        ImGui::ProgressBar(float(ed.exportProgress.rows.load())/std::max(1,int(ed.worldH)));
        if(ImGui::Button("Cancel export"))ed.exportProgress.cancel=true;
    }
    ImGui::BeginDisabled(ed.busy() || ed.worldW!=0 || ed.map.history.has_value());
    ImGui::Separator();
    const char *tools[] = {"Raise", "Lower", "Set height", "Smooth", "Flatten", "Paint material", "Set spawn", "Paint fishing habitat"};
    int t = int(ed.tool);
    if (ImGui::Combo("Tool", &t, tools, IM_ARRAYSIZE(tools))) {
        ed.tool = Tool(t);
    }
    ImGui::SliderFloat("Radius", &ed.radius, 1.0f, 40.0f);
    ImGui::SliderFloat("Strength", &ed.strength, 0.05f, 1.0f);
    float targetM = heightToM(int32_t(ed.targetHeight));
    if (ImGui::SliderFloat("Target height m", &targetM, heightToM(kMinH), heightToM(kMaxH))) {
        ed.targetHeight = heightFromM(targetM);
    }
    ImGui::Combo("Material", &ed.paintMat, kMatNames.data(), int(kMatNames.size()));
    ImGui::EndDisabled();
    if(ed.map.history && !ed.worldW)ImGui::TextWrapped("Clear history before editing terrain or moving the spawn.");
    const char *overlays[]{"None","Initial cover","Moisture","Drainage","Salinity","Geology","Fertility","Springs"};
    if(ImGui::Combo("Environment",&ed.ecologyOverlay,overlays,8))ed.dirtyTex=true;
    ImGui::BeginDisabled(ed.busy() || ed.worldW!=0);
    if(ImGui::Button("Check resource access")) {
        const auto a=resourceAccess(ed.map);
        std::snprintf(ed.status,sizeof(ed.status),"Walking distances (-1 missing): water %d, wood %d, forage %d, soil %d, stone %d, clay %d. %s",
            a.water,a.wood,a.forage,a.soil,a.stone,a.clay,a.essentials()?"Essentials accessible.":"Resource access incomplete.");
    }
    ImGui::EndDisabled();
    if(ImGui::Checkbox("Material overlay", &ed.showMaterial))ed.dirtyTex=true;
    if(ImGui::Checkbox("Water tint", &ed.showWater))ed.dirtyTex=true;
    ImGui::BeginDisabled(ed.busy() || ed.worldW!=0 || ed.map.history.has_value());
    const char* habitats[]={"Unclassified","River","Lake","Sea"};
    ImGui::Combo("Fishing habitat",&ed.paintHabitat,habitats,4);
    if(ImGui::Button("Classify fishing water")){classifyFishingMap(ed.map);ed.dirty=ed.dirtyTex=true;}
    ImGui::EndDisabled();
    if(ImGui::Checkbox("Habitat overlay",&ed.showHabitat))ed.dirtyTex=true;
    ImGui::SliderFloat("Zoom", &ed.zoom, 0.1f, 16.0f);
    ImGui::SameLine();
    if (ImGui::Button("Fit")) {
        ed.fitPending = true;
    }
    ImGui::Text("Size %u x %u  spawn (%.1f, %.1f)", ed.map.width, ed.map.height, ed.map.spawnX, ed.map.spawnY);
    if(ed.worldW) {
        ImGui::Text("World %u x %u tiles; preview %u x %u",ed.worldW,ed.worldH,ed.map.width,ed.map.height);
        ImGui::TextWrapped(ed.readOnly?"Read-only overview of an exported map.":"Preview shows broad landforms. Fine relief, trees and spawn access are resolved during export.");
    }
    ImGui::TextWrapped("%s", ed.status);
    ImGui::End();

    ImGui::SetNextWindowPos(ImVec2(8, 536), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(340, 420), ImGuiCond_FirstUseEver);
    ImGui::Begin("Generate");
    ImGui::BeginDisabled(ed.busy());
    int seed = int(ed.gen.seed);
    if (ImGui::InputInt("Seed", &seed)) {
        ed.gen.seed = uint32_t(std::max(0, seed));
    }
    ImGui::SeparatorText("Land");
    ImGui::SliderFloat("Plains height m", &ed.gen.landHeight, 2.0f, 80.0f);
    ImGui::SliderFloat("Mountains m", &ed.gen.mountainAmp, 0.0f, 8000.0f);
    ImGui::SliderFloat("Hills m", &ed.gen.hillAmp, 0.0f, 600.0f);
    ImGui::SliderFloat("Roughness", &ed.gen.roughness, 0.0f, 1.0f);
    ImGui::SliderFloat("Feature scale", &ed.gen.featureScale, 0.4f, 2.4f);
    ImGui::SliderFloat("Coast", &ed.gen.coast, 0.0f, 1.0f);
    ImGui::SliderFloat("Warp", &ed.gen.warp, 0.0f, 0.8f);
    ImGui::SeparatorText("Water");
    ImGui::SliderInt("Rivers", &ed.gen.riverCount, 0, 24);
    if (ImGui::IsItemHovered()) ImGui::SetTooltip("Adds connected lowland rivers; available routes depend on terrain.");
    ImGui::SliderInt("Lakes", &ed.gen.lakeCount, 0, 16);
    if(ed.worldW>4000 || ed.worldH>4000)
        ImGui::TextWrapped("Large worlds mix continents and coastal islands from 16, 32 and 64 km sources. River and lake counts apply per source.");
    ImGui::SeparatorText("Climate");
    if(!ed.map.spawnClimateSuitable) ImGui::TextWrapped("No accessible temperate start with essential resources. Adjust generation settings.");
    ImGui::SliderFloat("Desert", &ed.gen.desert, 0.0f, 1.0f);
    ImGui::SliderFloat("Woodland", &ed.gen.woodland, 0.f, 1.f);
    ImGui::SliderFloat("Meadow", &ed.gen.meadow, 0.f, 1.f);
    ImGui::SliderFloat("Moorland", &ed.gen.moorland, 0.f, 1.f);
    ImGui::SliderFloat("Wetland", &ed.gen.wetland, 0.f, 1.f);
    ImGui::SliderFloat("Rare features", &ed.gen.rareFeatures, 0.f, 1.f);
    ImGui::SliderInt("Soil min steps", &ed.gen.soilMin, 0, 40);
    ImGui::SliderInt("Soil max steps", &ed.gen.soilMax, 0, 40);
    if (ed.gen.soilMax < ed.gen.soilMin) {
        ed.gen.soilMax = ed.gen.soilMin;
    }
    if (ImGui::Button("Step 1: Generate terrain")) {
        newMap(ed,ed.worldW?ed.worldW:ed.map.width,ed.worldH?ed.worldH:ed.map.height);
    }
    ImGui::EndDisabled();
    ImGui::SeparatorText("Step 2: World history");
    const bool canReviseHistory=!ed.readOnly && (!ed.map.history || canClearMapHistory(ed.map));
    ImGui::BeginDisabled(ed.busy() || !canReviseHistory);
    int historySeed=int(ed.historyParams.seed);
    if(ImGui::InputInt("History seed",&historySeed))ed.historyParams.seed=uint32_t(std::max(0,historySeed));
    const auto historyWidth=ed.worldW?ed.worldW:ed.map.width,historyHeight=ed.worldH?ed.worldH:ed.map.height;
    if(!ed.busy() && !ed.readOnly && !ed.strokeActive && !ed.automaticHistoryTarget) {
        try {
            const auto &densityMap=canClearMapHistory(ed.map)?*ed.map.historyTerrain:ed.map;
            ed.automaticHistoryTarget=ed.worldW
                ? estimateLargeHistorySiteCount(densityMap,historyWidth,historyHeight,ed.generatedParams,ed.historyParams.maxRelief)
                : defaultHistorySiteCount(historyWidth,historyHeight,[&](int x,int y){return densityMap.at(x,y);},ed.historyParams.maxRelief);
        }catch(const std::exception &e){setStatus(ed,e.what());}
    }
    const unsigned automaticTarget=ed.automaticHistoryTarget;
    bool automaticDensity=ed.historyParams.siteCount==0;
    if(ImGui::Checkbox("Automatic site density",&automaticDensity))
        ed.historyParams.siteCount=automaticDensity?0:std::max(1u,automaticTarget);
    if(automaticDensity) {
        if(automaticTarget)ImGui::Text("Target: %u sites",automaticTarget);
        ImGui::TextWrapped(std::max(historyWidth,historyHeight)>4000
            ? "Large worlds scale sites to usable land, leaving more wilderness."
            : "Site count scales with map area.");
    }
    else {
        int siteCount=int(ed.historyParams.siteCount);
        if(ImGui::SliderInt("Historical sites",&siteCount,1,int(kMaxHistorySites)))ed.historyParams.siteCount=unsigned(siteCount);
    }
    if(ImGui::Button(ed.map.history?"Regenerate history":"Generate 2,000 years"))createHistory(ed,false);
    if(ed.map.history) {
        ImGui::SameLine();
        if(ImGui::Button("Clear history"))clearHistory(ed);
    }
    ImGui::EndDisabled();
    ImGui::InputText("History asset",ed.historyPath,sizeof(ed.historyPath));
    ImGui::BeginDisabled(ed.busy() || !canReviseHistory);
    if(ImGui::Button("Use saved history"))createHistory(ed,true);
    ImGui::EndDisabled();
    ImGui::BeginDisabled(ed.busy() || !ed.map.history);
    if(ImGui::Button("Save history asset")) {
        try {saveHistoryAsset(ed.historyPath,*ed.map.history,ed.worldW?ed.worldW:ed.map.width,ed.worldH?ed.worldH:ed.map.height);
            writeHistoryChronicle(std::string(ed.historyPath)+".txt",*ed.map.history);setStatus(ed,"Saved fixed history asset and readable chronicle.");}
        catch(const std::exception &e){setStatus(ed,e.what());}
    }
    ImGui::EndDisabled();
    ImGui::Checkbox("Show historical sites",&ed.showHistory);
    if(ed.map.history) {
        const auto &history=*ed.map.history;
        ImGui::Text("%zu sites, %zu documents and relics",history.sites.size(),history.relics.size());
        ImGui::TextWrapped(canReviseHistory
            ? "Change the seed or site count and regenerate, or clear history to restore the terrain. Both actions support Undo."
            : "This saved map has no original terrain to restore. Generate terrain to create editable history.");
        if(ImGui::TreeNode("Ages and surviving places")) {
            for(const auto &age:history.ages)ImGui::Text("%u-%u: %s",age.start,age.end,age.name.c_str());
            ImGuiListClipper clipper;clipper.Begin(int(history.sites.size()));
            while(clipper.Step())for(int i=clipper.DisplayStart;i<clipper.DisplayEnd;++i) {
                const auto &site=history.sites[size_t(i)];
                ImGui::BulletText("%s (%u%% remains)",site.name.c_str(),unsigned(site.condition));
                if(ImGui::IsItemHovered())ImGui::SetTooltip("Founded %u; abandoned %u\nWorld tile %u, %u; %u x %u tiles",site.founded,site.abandoned,site.x,site.y,site.w,site.h);
            }
            ImGui::TreePop();
        }
    }
    ImGui::End();

    ImGui::SetNextWindowPos(ImVec2(356, 8), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(1036, 884), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSizeConstraints(ImVec2(480, 360), ImVec2(FLT_MAX, FLT_MAX));
    ImGui::SetNextWindowCollapsed(false, ImGuiCond_Appearing);
    ImGui::Begin("Map");
    ImVec2 avail = ImGui::GetContentRegionAvail();
    if (avail.x < 64.0f) {
        avail.x = 800.0f;
    }
    if (avail.y < 64.0f) {
        avail.y = 600.0f;
    }
    if (ed.fitPending) {
        fitMap(ed, avail);
    }
    ImGui::InvisibleButton("canvas", avail);
    const ImVec2 origin = ImGui::GetItemRectMin();
    ImDrawList *dl = ImGui::GetWindowDrawList();
    if (ed.tex) {
        const ImVec2 img0(origin.x + ed.pan.x, origin.y + ed.pan.y);
        const ImVec2 img1(img0.x + float(ed.texW) * ed.zoom, img0.y + float(ed.texH) * ed.zoom);
        dl->AddImage((ImTextureID)(intptr_t)ed.tex, img0, img1);
        const float sx = origin.x + ed.pan.x + ed.map.spawnX * ed.zoom;
        const float sy = origin.y + ed.pan.y + (float(ed.texH - 1) - ed.map.spawnY) * ed.zoom;
        dl->AddCircle(ImVec2(sx, sy), 6.0f, IM_COL32(255, 40, 40, 255), 16, 2.0f);
        dl->AddCircleFilled(ImVec2(sx, sy), 3.0f, IM_COL32(255, 80, 80, 220));
        if(ed.showHistory && ed.map.history)for(const auto &site:ed.map.history->sites) {
            const float scaleX=ed.worldW?float(ed.map.width)/ed.worldW:1.f,scaleY=ed.worldH?float(ed.map.height)/ed.worldH:1.f;
            const float x=img0.x+(site.x+site.w*.5f)*scaleX*ed.zoom;
            const float y=img0.y+(ed.map.height-(site.y+site.h*.5f)*scaleY)*ed.zoom;
            const ImU32 color=site.kind==2?IM_COL32(230,165,70,255):site.kind==4?IM_COL32(180,180,205,255):IM_COL32(240,215,145,255);
            const float rx=std::max(3.f,site.w*.5f*scaleX*ed.zoom),ry=std::max(3.f,site.h*.5f*scaleY*ed.zoom);
            dl->AddRect(ImVec2(x-rx,y-ry),ImVec2(x+rx,y+ry),color,0,0,1.5f);
        }
    }
    ImGuiIO &io = ImGui::GetIO();
    if (ImGui::IsItemHovered()) {
        if (io.MouseWheel != 0.0f) {
            const float old = ed.zoom;
            ed.zoom = std::clamp(ed.zoom * (io.MouseWheel > 0 ? 1.15f : 1.0f / 1.15f), 0.1f, 32.0f);
            const ImVec2 m = io.MousePos;
            ed.pan.x = m.x - origin.x - (m.x - origin.x - ed.pan.x) * (ed.zoom / old);
            ed.pan.y = m.y - origin.y - (m.y - origin.y - ed.pan.y) * (ed.zoom / old);
        }
        if (ImGui::IsMouseDown(ImGuiMouseButton_Middle) || (ImGui::IsMouseDown(ImGuiMouseButton_Left) && io.KeyAlt)) {
            ed.pan.x += io.MouseDelta.x;
            ed.pan.y += io.MouseDelta.y;
        }
        const float mx = (io.MousePos.x - origin.x - ed.pan.x) / ed.zoom;
        const float myImg = (io.MousePos.y - origin.y - ed.pan.y) / ed.zoom;
        const int cx = int(std::floor(mx + 0.5f));
        const int cy = int(std::floor(float(ed.texH - 1) - myImg + 0.5f));
        if (cx >= 0 && cy >= 0 && cx < ed.map.cornerW() && cy < ed.map.cornerH()) {
            const Corner &c = ed.map.at(cx, cy);
            if(ed.worldW) {
                const float wx=float(cx)*ed.worldW/ed.map.width,wy=float(cy)*ed.worldH/ed.map.height;
                ImGui::SetTooltip("World (%.0f, %.0f) tiles | %.2f, %.2f km\n%.1f m  rock %.1f m  %s",
                    wx,wy,wx*.004f,wy*.004f,heightToM(c.height),heightToM(c.rock),kMatNames[c.material]);
            } else ImGui::SetTooltip("(%d, %d) %.1f m  rock %.1f m  %s", cx, cy, heightToM(c.height),
                                    heightToM(c.rock), kMatNames[c.material]);
            if (!ed.busy() && !ed.worldW && !ed.map.history && ImGui::IsMouseDown(ImGuiMouseButton_Left) && !io.KeyAlt) {
                if (ed.tool == Tool::Spawn) {
                    if (ImGui::IsMouseClicked(ImGuiMouseButton_Left)) {
                        pushUndo(ed);
                    }
                    ed.map.spawnX = std::clamp(mx, 0.05f, float(ed.map.width) - 0.05f);
                    ed.map.spawnY = std::clamp(float(ed.texH - 1) - myImg, 0.05f, float(ed.map.height) - 0.05f);
                    ed.dirty = true;
                } else {
                    if (!ed.strokeActive) {
                        pushUndo(ed);
                        ed.strokeActive = true;
                        ed.flattenH = c.height;
                    }
                    applyBrush(ed, cx, cy);
                }
            }
        }
    }
    if (!ImGui::IsMouseDown(ImGuiMouseButton_Left)) {
        if(ed.strokeActive)ed.automaticHistoryTarget=0;
        ed.strokeActive = false;
    }
    ImGui::End();
}

} // namespace

int main(int argc, char **argv) {
    auto printStats = [](const YMap &m) {
        int wet = 0;
        std::array<int,yonder::terrainMaterialCount> matN{};
        int32_t mn = kMaxH;
        int32_t mx = kMinH;
        for (const Corner &c : m.corners) {
            mn = std::min(mn, c.height);
            mx = std::max(mx, c.height);
            if (c.height < kWaterH) {
                ++wet;
            }
            if (yonder::validTerrainMaterial(c.material)) {
                ++matN[c.material];
            }
        }
        const float n = std::max(1.0f, float(m.corners.size()));
        const int sx = std::clamp(int(m.spawnX), 0, int(m.cornerW()) - 1);
        const int sy = std::clamp(int(m.spawnY), 0, int(m.cornerH()) - 1);
        std::printf("%u x %u  height %.0f..%.0f m  water %.1f%%  spawn %.1f %.1f (%.1f m)\n", m.width, m.height,
                    heightToM(mn), heightToM(mx), 100.0f * float(wet) / n, m.spawnX, m.spawnY,
                    heightToM(m.at(sx, sy).height));
        for(size_t i=0;i<matN.size();++i) if(matN[i])
            std::printf("  %s %.1f%%",kMatNames[i],100.f*float(matN[i])/n);
        std::printf("  trees %zu\n",m.trees.size());
        const auto access=resourceAccess(m);
        std::printf("  walk distances (-1 unavailable): water %d wood %d forage %d soil %d stone %d clay %d; %s\n",
            access.water,access.wood,access.forage,access.soil,access.stone,access.clay,
            access.essentials()?"essential resource access passed":"essential resources missing/out of reach");
        for(size_t i=6;i<access.habitats.size();++i)if(!access.habitats[i])
            std::printf("  absent specialist habitat: %s\n",kMatNames[i]);
        if(m.history)std::printf("  history: %u years, seed %u, %zu ages, %zu kingdoms, %zu events, %zu sites, %zu relics\n",m.history->present,m.history->seed,m.history->ages.size(),m.history->polities.size(),m.history->events.size(),m.history->sites.size(),m.history->relics.size());
        if(!m.ecology) std::printf("  ecology: legacy map (no generated ecology)\n");
        else {
            std::array<size_t,yonder::terrainMaterialCount> covers{};
            size_t springs=0,pineHabitat=0,capacity=0;
            const auto &e=*m.ecology;
            for(size_t i=0;i<e.tiles.size();i+=9) {
                ++covers[e.tiles[i+8]&31];
                springs+=(e.tiles[i+6]&2)!=0;pineHabitat+=(e.tiles[i+6]&1)!=0;
            }
            for(auto c:e.treeCapacity) capacity+=c;
            std::printf("  ecology: format 1 generator %u, %zu chunks, %zu natural-tree capacity, %zu pine-suitable tiles, %zu springs\n",
                        e.generationVersion,e.treeCapacity.size(),capacity,pineHabitat,springs);
            for(size_t id=0;id<covers.size();++id) if(covers[id])
                std::printf("    initial cover %zu: %zu tiles\n",id,covers[id]);
        }
    };

    if (argc >= 3 && std::strcmp(argv[1], "--check") == 0) {
        YMap m;
        const std::string err = ymapLoad(argv[2], m);
        if (!err.empty()) {
            std::fprintf(stderr, "%s\n", err.c_str());
            return 1;
        }
        printStats(m);
        return 0;
    }

    if(argc>=4 && std::strcmp(argv[1],"--add-history")==0) {
        try {
            if(argc>6)throw std::runtime_error("Usage: --add-history INPUT.ymap OUTPUT.ymap [HISTORY_SEED] [SITES|auto]");
            const auto number=[](const char *text,uint64_t max) {
                char *end=nullptr;const auto n=std::strtoull(text,&end,10);
                if(end==text||*end||n>max||*text<'0'||*text>'9')throw std::runtime_error("Invalid history seed or site count");
                return n;
            };
            HistoryParams history;history.seed=argc>4?uint32_t(number(argv[4],UINT32_MAX)):1;
            if(argc>5 && std::strcmp(argv[5],"auto")!=0)history.siteCount=unsigned(number(argv[5],kMaxHistorySites));
            YMap map;const auto error=ymapLoad(argv[2],map);if(!error.empty())throw std::runtime_error(error);
            generateMapHistory(map,history);
            const auto saved=ymapSave(argv[3],map);if(!saved.empty())throw std::runtime_error(saved);
            saveHistoryAsset(std::string(argv[3])+".yhistory",*map.history,map.width,map.height);
            writeHistoryChronicle(std::string(argv[3])+".history.txt",*map.history);printStats(map);return 0;
        }catch(const std::exception &e){std::fprintf(stderr,"%s\n",e.what());return 1;}
    }

    if (argc >= 2 && std::strcmp(argv[1], "--generate-check") == 0) {
        YMap m;
        m.resize(128, 128);
        GenParams p;
        p.seed = argc > 2 ? uint32_t(std::max(0, std::atoi(argv[2]))) : 1u;
        generateMap(m, p);
        int32_t mn = kMaxH;
        int32_t mx = kMinH;
        for (const Corner &c : m.corners) {
            if (c.height < kMinH || c.height > kMaxH || c.rock < kMinH || c.rock > kMaxH || c.rock > c.height ||
                !yonder::validTerrainMaterial(c.material)) {
                std::fprintf(stderr, "invalid corner\n");
                return 1;
            }
            mn = std::min(mn, c.height);
            mx = std::max(mx, c.height);
        }
        if (mx - mn < 80) {
            std::fprintf(stderr, "too flat (%.0f..%.0f m)\n", heightToM(mn), heightToM(mx));
            return 1;
        }
        const Corner &spawn = m.at(int(m.spawnX), int(m.spawnY));
        if (spawn.height < kWaterH) {
            std::fprintf(stderr, "spawn in water\n");
            return 1;
        }
        const int cw = m.cornerW();
        const int ch = m.cornerH();
        for (int x = 0; x < cw; ++x) {
            if (m.at(x, 0).height >= kWaterH || m.at(x, ch - 1).height >= kWaterH) {
                std::fprintf(stderr, "dry map edge\n");
                return 1;
            }
        }
        for (int y = 0; y < ch; ++y) {
            if (m.at(0, y).height >= kWaterH || m.at(cw - 1, y).height >= kWaterH) {
                std::fprintf(stderr, "dry map edge\n");
                return 1;
            }
        }
        if (m.trees.empty()) {
            std::fprintf(stderr, "no trees\n");
            return 1;
        }
        std::unordered_set<uint32_t> treeTiles;
        treeTiles.reserve(m.trees.size());
        for (const MapTree &t : m.trees) {
            const uint32_t key = (uint32_t(t.tileX) << 16) | uint32_t(t.tileY);
            if (!treeTiles.insert(key).second) {
                std::fprintf(stderr, "two trees on one tile\n");
                return 1;
            }
        }
        printStats(m);
        return 0;
    }

    if (argc >= 3 && std::strcmp(argv[1], "--generate") == 0) {
        int w = 512;
        int h = 512;
        uint32_t seed = 1;
        if (argc > 3) {
            w = std::max(1, std::atoi(argv[3]));
        }
        if (argc > 4) {
            h = std::max(1, std::atoi(argv[4]));
        }
        if (argc > 5) {
            seed = uint32_t(std::max(0, std::atoi(argv[5])));
        }
        if(w>kLargeMapMaxSize||h>kLargeMapMaxSize){std::fprintf(stderr,"maximum size is 32768 tiles per axis\n");return 1;}
        GenParams p;
        p.seed = seed;
        try { for(int i=6;i<argc;++i) {
            auto value=[&](){
                if(i+1>=argc)throw std::runtime_error("missing generation option value");
                char *end=nullptr;const char *arg=argv[++i];float v=std::strtof(arg,&end);
                if(end==arg || *end || !std::isfinite(v) || v<0 || v>1)
                    throw std::runtime_error("generation option value must be a number from 0 to 1");
                return v;
            };
            if(std::strcmp(argv[i],"--woodland")==0)p.woodland=value();
            else if(std::strcmp(argv[i],"--meadow")==0)p.meadow=value();
            else if(std::strcmp(argv[i],"--moorland")==0)p.moorland=value();
            else if(std::strcmp(argv[i],"--wetland")==0)p.wetland=value();
            else if(std::strcmp(argv[i],"--rare-features")==0)p.rareFeatures=value();
            else {std::fprintf(stderr,"unknown generation option: %s\n",argv[i]);return 1;}
        }
        } catch(const std::exception &e) {std::fprintf(stderr,"%s\n",e.what());return 1;}
        if(w>2048||h>2048) {
            const auto preview=generateLargePreview(uint16_t(w),uint16_t(h),p);
            const auto result=exportLargeMap(argv[2],uint16_t(w),uint16_t(h),preview,p);
            if(!result.error.empty()){std::fprintf(stderr,"%s\n",result.error.c_str());return 1;}
            std::printf("Saved %dx%d tiles, %.2f GB, %u trees; spawn resources %s\n",w,h,double(result.bytes)/1e9,result.trees,result.essentials?"verified":"incomplete");return 0;
        }
        YMap m;m.resize(uint16_t(w),uint16_t(h));generateMap(m, p);
        const std::string err = ymapSave(argv[2], m);
        if (!err.empty()) {
            std::fprintf(stderr, "%s\n", err.c_str());
            return 1;
        }
        printStats(m);
        return 0;
    }

    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER) != 0) {
        std::fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    SDL_Window *win = SDL_CreateWindow(
        "Yonder Map Editor",
        SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
        1400, 900,
        SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI
    );
    SDL_Renderer *ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!win || !ren) {
        std::fprintf(stderr, "SDL window: %s\n", SDL_GetError());
        return 1;
    }

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGui::GetIO().IniFilename = "yonder_map_editor.ini";
    ImGui::StyleColorsDark();
    ImGui_ImplSDL2_InitForSDLRenderer(win, ren);
    ImGui_ImplSDLRenderer2_Init(ren);

    Editor ed;
    const std::string def = findDefaultPath();
    std::snprintf(ed.path, sizeof(ed.path), "%s", def.c_str());
    if (argc > 1) {
        std::snprintf(ed.path, sizeof(ed.path), "%s", argv[1]);
        loadPath(ed);
        ed.undo.clear();
    } else {
        if (!loadPath(ed)) {
            ed.map.resize(512, 512);
            generateMap(ed.map, ed.gen);
            ed.dirtyTex = true;
            ed.fitPending = true;
            setStatus(ed, "Generated a 512x512 starting map.");
        }
    }

    bool running = true;
    while (running) {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            ImGui_ImplSDL2_ProcessEvent(&e);
            if (e.type == SDL_QUIT) {
                running = false;
            }
        }
        ImGui_ImplSDLRenderer2_NewFrame();
        ImGui_ImplSDL2_NewFrame();
        ImGui::NewFrame();
        drawUi(ed, ren);
        ImGui::Render();
        const ImGuiIO &io = ImGui::GetIO();
        SDL_RenderSetScale(ren, io.DisplayFramebufferScale.x, io.DisplayFramebufferScale.y);
        SDL_SetRenderDrawColor(ren, 20, 22, 28, 255);
        SDL_RenderClear(ren);
        ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), ren);
        SDL_RenderPresent(ren);
    }

    if (ed.tex) {
        SDL_DestroyTexture(ed.tex);
    }
    ed.exportProgress.cancel=true;
    if(ed.exportJob.valid())ed.exportJob.wait();
    if(ed.previewJob.valid())ed.previewJob.wait();
    ImGui_ImplSDLRenderer2_Shutdown();
    ImGui_ImplSDL2_Shutdown();
    ImGui::DestroyContext();
    SDL_DestroyRenderer(ren);
    SDL_DestroyWindow(win);
    SDL_Quit();
    return 0;
}
