#include "Hud.h"
#include <algorithm>
#include <cstdio>
#include <sstream>
namespace yonder {
void Hud::drawDocuments(const HudCallbacks& cb) {
    ImGui::SetNextWindowSize(ImVec2(620,700),ImGuiCond_FirstUseEver);
    if(!ImGui::Begin("Writing desk",&documentVisible)) { ImGui::End(); return; }
    auto send=[&](uint8_t op,EntityId id,EntityId aux,const std::string& text="") { if(cb.documentCommand) cb.documentCommand(op,id,aux,text); };
    auto slot=[&](const char* label,EntityId& id) {
        const InvItem* found=nullptr;
        if(inventory) for(const auto& i:*inventory) if(i.id==id) found=&i;
        ImGui::PushID(label);
        ImGui::Button(found ? itemName(found->type) : label,ImVec2(-1,30));
        if(ImGui::BeginDragDropTarget()) {
            struct Drag { EntityId id; uint8_t source; };
            if(const auto* p=ImGui::AcceptDragDropPayload("YONDER_INVENTORY_ITEM"))
                if(p->DataSize==sizeof(Drag)) id=static_cast<const Drag*>(p->Data)->id;
            ImGui::EndDragDropTarget();
        }
        ImGui::PopID();
    };
    if(ImGui::BeginTabBar("document-tabs")) {
        const int requestedTab=documentTab;documentTab=-1;
        if(ImGui::BeginTabItem("Read & write",nullptr,requestedTab==0?ImGuiTabItemFlags_SetSelected:0)) {
            slot("Drop a document here",documentId);
            if(ImGui::Button("Read")) send(0,documentId,1);
            ImGui::SameLine(); ImGui::Text("Page %u / %u | QL %.2f | %u characters",documentPage,documentPages,documentQuality,documentCharacters);
            if(documentPage>1 && ImGui::Button("Previous")) send(0,documentId,documentPage-1);
            if(documentPage<documentPages) { ImGui::SameLine(); if(ImGui::Button("Next")) send(0,documentId,documentPage+1); }
            ImGui::PushStyleColor(ImGuiCol_ChildBg,ImVec4(.89f,.85f,.73f,1));
            ImGui::PushStyleColor(ImGuiCol_Text,ImVec4(.12f,.10f,.07f,1));
            ImGui::BeginChild("page",ImVec2(0,230),ImGuiChildFlags_Borders);
            ImGui::TextWrapped("%s",documentText.c_str());
            if(!documentClue.empty()) { ImGui::Separator(); ImGui::TextWrapped("%s",documentClue.c_str()); }
            ImGui::EndChild(); ImGui::PopStyleColor(2);
            slot("Drop a fountain pen here",documentPen);
            ImGui::InputTextMultiline("Append text",documentDraft,sizeof(documentDraft),ImVec2(-1,110));
            ImGui::TextWrapped("2,000 characters per page. Committed ink cannot be erased.");
            if(ImGui::Button("Commit writing")) send(1,documentId,documentPen,documentDraft);
            ImGui::SameLine(); if(ImGui::Button("Destroy document...")) ImGui::OpenPopup("Destroy document");
            if(ImGui::BeginPopupModal("Destroy document",nullptr,ImGuiWindowFlags_AlwaysAutoResize)) {
                ImGui::TextUnformatted("Permanently destroy this document?");
                if(ImGui::Button("Destroy")) { send(7,documentId,0); ImGui::CloseCurrentPopup(); }
                ImGui::SameLine(); if(ImGui::Button("Cancel")) ImGui::CloseCurrentPopup(); ImGui::EndPopup();
            }
            ImGui::EndTabItem();
        }
        if(ImGui::BeginTabItem("Form contract",nullptr,requestedTab==1?ImGuiTabItemFlags_SetSelected:0)) {
            slot("Drop blank paper here",documentBlank); slot("Drop a fountain pen here",documentPen);
            static int kind=0; ImGui::RadioButton("Coin promise",&kind,0); ImGui::SameLine(); ImGui::RadioButton("Item promise",&kind,1);
            static int copper=0,silver=1,gold=0; static float quality=10,kg=20;
            std::ostringstream terms;
            if(kind==0) { ImGui::InputInt("Copper",&copper); ImGui::InputInt("Silver",&silver); ImGui::InputInt("Gold",&gold); terms<<copper<<','<<silver<<','<<gold; }
            else { slot("Drop an example item (not consumed)",documentSample); ImGui::InputFloat("Minimum quality",&quality); ImGui::InputFloat("Minimum kg",&kg); terms<<documentSample<<','<<quality<<','<<kg; }
            ImGui::TextWrapped("I, <your name>, promise to give the holder of this note no less than ...");
            ImGui::TextWrapped("A voluntary promise, backed by your reputation. Lawkeeper and materials limit its quality. Copper, silver and gold have no fixed exchange rates.");
            if(ImGui::Button("Preview promise")) send(uint8_t(11+kind),documentBlank,documentPen,terms.str());
            ImGui::TextWrapped("%s",contractPreview.c_str());
            if(ImGui::Button("Sign contract")) send(uint8_t(2+kind),documentBlank,documentPen,terms.str());
            ImGui::SeparatorText("Handwritten copy");
            slot("Drop source IOU here",documentId);
            ImGui::TextWrapped("Activate your pen first. Copying an IOU is forgery and decreases alignment.");
            if(ImGui::Button("Forge one copy")) send(6,documentId,documentBlank);
            ImGui::EndTabItem();
        }
        if(ImGui::BeginTabItem("Materials",nullptr,requestedTab==2?ImGuiTabItemFlags_SetSelected:0)) {
            slot("Drop a water container here",documentWater);
            ImGui::TextWrapped("Pulp: 0.1 kg fibre + 0.4 L water.");
            if(ImGui::Button("Make pulp")) send(8,documentWater,0);
            slot("Drop an ink bottle here",documentBottle);
            ImGui::TextWrapped("100 mL ink: 0.01 kg charcoal + 0.01 kg dough + 0.08 L water. Use an empty bottle.");
            if(ImGui::Button("Make ink")) send(9,documentBottle,documentWater);
            slot("Drop a fountain pen here",documentPen);
            if(ImGui::Button("Refill pen")) send(4,documentPen,documentBottle);
            ImGui::SeparatorText("Coin stacks"); slot("Drop coin stack here",documentSample);
            static int split=1; ImGui::InputInt("Coins to split",&split);
            if(ImGui::Button("Split stack")) send(16,documentSample,std::max(1,split));
            ImGui::TextWrapped("Activate one stack and right-click another matching stack to combine them.");
            ImGui::EndTabItem();
        }
        if(ImGui::BeginTabItem("Bind & print",nullptr,requestedTab==3?ImGuiTabItemFlags_SetSelected:0)) {
            slot("Drop a written page here",documentId);
            if(ImGui::Button("Append page to binding order") && documentId && bindingPages.size()<100 && std::find(bindingPages.begin(),bindingPages.end(),documentId)==bindingPages.end()) bindingPages.push_back(documentId);
            for(size_t n=0;n<bindingPages.size();++n) { ImGui::PushID(int(n)); ImGui::Text("Page %zu: %llu",n+1,(unsigned long long)bindingPages[n]); ImGui::SameLine(); if(ImGui::SmallButton("Remove")) { bindingPages.erase(bindingPages.begin()+n); ImGui::PopID(); break; } ImGui::PopID(); }
            ImGui::TextWrapped("Binding needs 0.1 kg leather and 0.02 kg thread. Page order becomes permanent.");
            if(ImGui::Button("Bind book")) { std::ostringstream ids; for(auto id:bindingPages) { if(ids.tellp()>0) ids<<','; ids<<id; } send(5,documentId,0,ids.str()); }
            ImGui::SeparatorText("Printing press");
            slot("Drop source document here",documentId); slot("Drop blank paper here",documentBlank);
            ImGui::TextWrapped("Select a nearby press using its context menu. Printing consumes paper and bottled ink. IOUs print as reference copies.");
            if(ImGui::Button("Print page / reference copy")) send(10,documentId,documentPress,std::to_string(documentBlank));
            if(ImGui::Button("Print whole book")) { autoPrinting=true; send(13,documentId,documentPress); }
            ImGui::Text("Print job: %u / %u pages",printDone,printPages);
            if(printDone<printPages && ImGui::Button("Resume printing")) { autoPrinting=true; send(14,documentPress,printDone+1); }
            ImGui::TextWrapped("Book printing reserves all paper, ink and binding materials. Close this desk to pause after the current page; resume at the same press.");
            ImGui::EndTabItem();
        }
        ImGui::EndTabBar();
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
                ImGui::TextWrapped("%s | QL %.2f | damage %u | %.3f kg",itemName(i.type),i.quality,i.damage,i.weight);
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
