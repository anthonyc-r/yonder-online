#include "Hud.h"
#include <algorithm>
#include <cstdio>
#include <sstream>
namespace yonder {
namespace { float scaled(float pixels) { return pixels*ImGui::GetFontSize()/13.f; } }
void Hud::drawDocuments(const HudCallbacks& cb) {
    const bool writing=documentMode==DocumentMode::Write;
    const bool contract=documentMode==DocumentMode::Contract;
    // Keep the paper width stable while letting its height fit the contents.
    // A fill-width child cannot supply an intrinsic width to AlwaysAutoResize.
    const float width=std::min(scaled(420),std::max(1.f,ImGui::GetIO().DisplaySize.x-2*ImGui::GetStyle().WindowPadding.x));
    ImGui::SetNextWindowSize(ImVec2(width,0),ImGuiCond_Always);
    if(documentFocus) {
        ImGui::SetNextWindowCollapsed(false,ImGuiCond_Always);
        ImGui::SetNextWindowFocus();
        documentFocus=false;
    }
    ImGui::PushStyleColor(ImGuiCol_WindowBg,ImVec4(.89f,.85f,.73f,1));
    ImGui::PushStyleColor(ImGuiCol_Text,ImVec4(.12f,.10f,.07f,1));
    ImGui::PushStyleColor(ImGuiCol_FrameBg,ImVec4(.95f,.91f,.79f,1));
    ImGui::PushStyleColor(ImGuiCol_Button,ImVec4(.74f,.67f,.52f,1));
    ImGui::PushStyleColor(ImGuiCol_ButtonHovered,ImVec4(.82f,.76f,.61f,1));
    if(!ImGui::Begin(contract?"Form contract":writing?"Write":"Read",&documentVisible,ImGuiWindowFlags_AlwaysAutoResize)) {
        ImGui::End();ImGui::PopStyleColor(5);return;
    }
    auto send=[&](uint8_t op,const std::string& text) { if(cb.documentCommand) cb.documentCommand(op,documentId,documentPen,text); };
    if(!documentReady) ImGui::TextUnformatted("Loading...");
    else if(contract) {
        ImGui::TextWrapped("I, %s, promise to give the holder of this note no less than ...",user?user->c_str():"...");
        ImGui::BeginDisabled(documentPending);
        ImGui::RadioButton("Coins",&contractKind,0);ImGui::SameLine();ImGui::RadioButton("Item",&contractKind,1);
        std::ostringstream terms;
        if(contractKind==0) {
            ImGui::SetNextItemWidth(scaled(150));ImGui::InputInt("Copper",&contractCopper);
            ImGui::SetNextItemWidth(scaled(150));ImGui::InputInt("Silver",&contractSilver);
            ImGui::SetNextItemWidth(scaled(150));ImGui::InputInt("Gold",&contractGold);
            terms<<contractCopper<<','<<contractSilver<<','<<contractGold;
        } else {
            const InvItem* sample=nullptr;
            if(inventory) for(const auto& i:*inventory) if(i.id==documentSample) sample=&i;
            ImGui::Button(sample?itemName(sample->type):"Drop example item",ImVec2(-1,scaled(32)));
            if(ImGui::BeginDragDropTarget()) {
                struct Drag { EntityId id; uint8_t source; };
                if(const auto* p=ImGui::AcceptDragDropPayload("YONDER_INVENTORY_ITEM"))
                    if(p->DataSize==sizeof(Drag)) documentSample=static_cast<const Drag*>(p->Data)->id;
                ImGui::EndDragDropTarget();
            }
            ImGui::SetNextItemWidth(scaled(150));ImGui::InputFloat("Minimum quality",&contractMinimumQuality);
            ImGui::SetNextItemWidth(scaled(150));ImGui::InputFloat("Weight (kg)",&contractWeight);
            terms<<documentSample<<','<<contractMinimumQuality<<','<<contractWeight;
        }
        if(ImGui::SmallButton("Finish")) send(uint8_t(2+contractKind),terms.str());
        ImGui::EndDisabled();
    } else {
        if(!documentText.empty()) {
            ImGui::BeginChild("page",ImVec2(0,scaled(writing?120:280)),ImGuiChildFlags_Borders);
            ImGui::TextWrapped("%s",documentText.c_str());
            if(!documentClue.empty()) ImGui::TextWrapped("%s",documentClue.c_str());
            ImGui::EndChild();
        }
        if(writing) {
            ImGui::BeginDisabled(documentPending);
            ImGui::PushStyleColor(ImGuiCol_FrameBg,ImVec4(.95f,.91f,.79f,1));
            ImGui::InputTextMultiline("##letter",documentDraft,sizeof(documentDraft),ImVec2(-1,scaled(180)));
            ImGui::PopStyleColor();
            ImGui::Text("%u / 2,000 characters already written",documentCharacters);
            ImGui::BeginDisabled(documentDraft[0]==0);
            if(ImGui::SmallButton("Finish")) send(1,documentDraft);
            ImGui::EndDisabled();ImGui::EndDisabled();
        } else if(documentPages>1) {
            if(documentPage>1 && ImGui::SmallButton("Previous") && cb.documentCommand) cb.documentCommand(0,documentId,documentPage-1,"");
            ImGui::SameLine();ImGui::Text("%u / %u",documentPage,documentPages);
            if(documentPage<documentPages) {ImGui::SameLine();if(ImGui::SmallButton("Next") && cb.documentCommand) cb.documentCommand(0,documentId,documentPage+1,"");}
        } else if(documentText.empty()) ImGui::TextUnformatted("Blank paper.");
        if(documentPending) ImGui::TextUnformatted("Writing...");
    }
    ImGui::End();ImGui::PopStyleColor(5);
}

bool Hud::drawDocumentContext(uint16_t action,const HudCallbacks& cb) {
    if(action!=1148) return false;
    if(ImGui::BeginMenu("Split coins")) {
        static int count=1;ImGui::SetNextItemWidth(scaled(130));ImGui::InputInt("Count",&count);
        if(count>0 && ImGui::SmallButton("Split")) {if(cb.documentCommand)cb.documentCommand(16,contextDocumentId,count,"");ImGui::CloseCurrentPopup();}
        ImGui::EndMenu();
    }
    return true;
}

void Hud::drawDocumentDrop(const HudCallbacks& cb) {
    // Modeless, anchored to the context click: inventory stays usable for dragging.
    ImGui::SetNextWindowPos(documentDropPosition,ImGuiCond_Appearing);
    ImGui::SetNextWindowSize(ImVec2(scaled(220),0),ImGuiCond_Appearing);
    ImGui::Begin("##documentDrop",nullptr,ImGuiWindowFlags_NoTitleBar|ImGuiWindowFlags_AlwaysAutoResize|ImGuiWindowFlags_NoSavedSettings);
    ImGui::TextUnformatted(documentDropMode==17?"Copy":"Print");ImGui::SameLine();
    if(ImGui::SmallButton("x") || ImGui::IsKeyPressed(ImGuiKey_Escape)) documentDropMode=-1;
    if(documentDropMode==17) {ImGui::SetNextItemWidth(scaled(120));ImGui::InputInt("Page",&copyPage);}
    ImGui::Button("Drop blank paper",ImVec2(scaled(190),scaled(32)));
    if(ImGui::BeginDragDropTarget()) {
        struct Drag { EntityId id; uint8_t source; };
        if(const auto* p=ImGui::AcceptDragDropPayload("YONDER_INVENTORY_ITEM")) {
            if(p->DataSize==sizeof(Drag) && cb.documentCommand && documentDropMode>=0) {
                auto blank=static_cast<const Drag*>(p->Data)->id;
                if(documentDropMode==17) cb.documentCommand(17,copySource,blank,std::to_string(std::max(1,copyPage)));
                else cb.documentCommand(10,copySource,copyPress,std::to_string(blank));
                documentDropMode=-1;
            }
        }
        ImGui::EndDragDropTarget();
    }
    ImGui::End();
}
}
namespace yonder {
void Hud::drawTrade(const HudCallbacks& cb) {
    auto send=[&](uint8_t op,EntityId id=0,uint32_t count=0) { if(cb.tradeCommand) cb.tradeCommand(op,trade.id,trade.revision,id,count); };
    ImGui::SetNextWindowSize(ImVec2(720,420),ImGuiCond_FirstUseEver);
    if(!ImGui::Begin("Trade",&tradeVisible)) { ImGui::End(); if(!tradeVisible) send(5); return; }
    ImGui::Text("Trading with %s",trade.peer.c_str());
    const bool frozen=trade.committing || (trade.own.finalized && trade.other.finalized);
    static int quantity=0;
    ImGui::BeginDisabled(frozen);
    ImGui::InputInt("Coins offered (0 = whole stack)",&quantity);
    ImGui::EndDisabled();
    if(ImGui::BeginTable("offers",2,ImGuiTableFlags_Borders)) {
        ImGui::TableSetupColumn("Your offer"); ImGui::TableSetupColumn("Their offer"); ImGui::TableHeadersRow(); ImGui::TableNextRow();
        for(int side=0;side<2;++side) {
            ImGui::TableSetColumnIndex(side); const auto& offer=side ? trade.other : trade.own;
            if(side==0) {
                ImGui::BeginDisabled(frozen);
                ImGui::Button("Drop items here",ImVec2(-1,40));
                if(!frozen && ImGui::BeginDragDropTarget()) {
                    struct Drag { EntityId id; uint8_t source; };
                    if(const auto* p=ImGui::AcceptDragDropPayload("YONDER_INVENTORY_ITEM"))
                        if(p->DataSize==sizeof(Drag)) send(1,static_cast<const Drag*>(p->Data)->id,uint32_t(std::max(0,quantity)));
                    ImGui::EndDragDropTarget();
                }
                ImGui::EndDisabled();
            }
            for(const auto& i:offer.items) {
                ImGui::PushID(side); ImGui::PushID(std::to_string(i.id).c_str());
                ImGui::TextWrapped("%s | QL %.2f | damage %u | %.3f kg",itemDisplayName(i).c_str(),i.quality,i.damage,i.weight);
                for(const auto& g:i.gems) {const char* names[]={"","diamond","ruby","sapphire","emerald","amethyst","topaz"};
                    ImGui::Text("%s %.3f ct | natural %.2f | cut %.2f | damage %u",names[g.species],g.microkilograms/200.0,g.naturalQuality,g.cutQuality,g.damage);
                    if(g.socket<5)ImGui::Text("Setting %u | craftsmanship %.2f",g.socket+1,g.settingQuality);
                }
                if(i.coins) ImGui::Text("%u coins",i.coins);
                const auto t=uint16_t(i.type);
                if(t==307 || t==313 || t==314 || t==315) if(ImGui::SmallButton("Read document") && cb.documentCommand) cb.documentCommand(0,i.id,1,"");
                if(side==0) { ImGui::BeginDisabled(frozen); if(ImGui::SmallButton("Remove")) send(2,i.id); ImGui::EndDisabled(); }
                ImGui::PopID(); ImGui::PopID();
            }
            ImGui::TextUnformatted(offer.accepted ? "Accepted" : offer.finalized ? "Finalized" : "Reviewing");
        }
        ImGui::EndTable();
    }
    bool finalized=trade.own.finalized;
    ImGui::BeginDisabled(frozen || finalized);
    if(ImGui::Checkbox("Finalize",&finalized) && finalized) send(3);
    ImGui::EndDisabled();
    ImGui::SameLine(); ImGui::BeginDisabled(!frozen || trade.committing || trade.own.accepted);
    if(ImGui::Button("Accept")) send(4); ImGui::EndDisabled();
    ImGui::SameLine(); ImGui::BeginDisabled(trade.committing); if(ImGui::Button("Cancel")) send(5); ImGui::EndDisabled();
    ImGui::TextWrapped(trade.committing ? "Saving exchange..." : "Both players must finalize and accept. Changing an offer clears both confirmations.");
    ImGui::End();
    if(!tradeVisible) send(5);
}
}
