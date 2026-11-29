#include "Hud.h"
#include <imgui_internal.h>
#include <cstdio>
#include <iostream>
#include <stdexcept>

static void require(bool value,const char* message) {
    if(!value) throw std::runtime_error(message);
}

int main() {
    ImGui::CreateContext();
    auto& io=ImGui::GetIO();io.IniFilename=nullptr;io.DisplaySize=ImVec2(1280,900);
    unsigned char* pixels;int width,height;io.Fonts->GetTexDataAsRGBA32(&pixels,&width,&height);
    yonder::Hud hud;hud.invVisible=false;
    yonder::HudCallbacks cb;
    struct Request {uint16_t action;yonder::ContextTarget target;uint64_t arg,aux;std::string text;};
    std::vector<Request> requests;
    cb.civicContext=[&](uint16_t action,const yonder::ContextTarget& target,uint64_t arg,uint64_t aux,const std::string& text) {
        requests.push_back({action,target,arg,aux,text});return true;
    };
    std::string rendered;
    const auto frame=[&](ImVec2 mouse=ImVec2(0,0),bool down=false) {
        io.DeltaTime=1.f/60.f;io.AddMousePosEvent(mouse.x,mouse.y);io.AddMouseButtonEvent(0,down);
        ImGui::NewFrame();ImGui::LogToBuffer(0);hud.draw(cb);
        rendered=ImGui::GetCurrentContext()->LogBuffer.c_str();ImGui::LogFinish();ImGui::Render();
    };
    const auto finish=[&](const char* title) {
        frame();frame();
        auto* window=ImGui::FindWindowByName(title);require(window,"Missing civic form");
        const auto& style=ImGui::GetStyle();
        const ImVec2 button(window->Pos.x+style.WindowPadding.x+20,window->Pos.y+window->Size.y-style.WindowPadding.y-ImGui::GetFontSize()/2);
        frame(button);frame(button,true);frame(button);
    };
    const yonder::ContextTarget token{4,0,0,0,0x0400000000000042ULL};
    require(hud.openCivic(2212,token),"Proclamation context did not open");
    std::snprintf(hud.civicDraft,sizeof(hud.civicDraft),"Alderbrook");frame();frame();
    require(requests.empty(),"Proclamation unexpectedly reads global civic records");
    hud.contextDocumentId=999;hud.civicX=110;hud.civicY=120;
    finish("Proclaim kingdom name###civic-context");
    require(requests.size()==1 && requests[0].action==2212 && requests[0].text=="Alderbrook" && yonder::sameContextTarget(requests[0].target,token),
        "Proclamation lost the clicked token or text");
    finish("Proclaim kingdom name###civic-context");require(requests.size()==1,"Pending proclamation submitted twice");
    yonder::Incoming response;response.kind=yonder::Incoming::Kind::CivicState;
    response.civicAction=2212;response.civicTarget=token;response.civicTarget.id++;
    hud.receiveCivic(response);require(hud.civicPending && hud.civicVisible,"Another facility's response closed this form");
    response.civicTarget=token;response.kind=yonder::Incoming::Kind::CommandResult;response.commandStatus=0;
    hud.receiveCivic(response);require(hud.civicPending,"Admission was mistaken for completed proclamation");
    response.commandStatus=2;hud.receiveCivic(response);
    require(!hud.civicPending && hud.civicVisible && std::string(hud.civicDraft)=="Alderbrook","Rejected proclamation lost its draft");
    finish("Proclaim kingdom name###civic-context");response.commandStatus=1;hud.receiveCivic(response);
    require(!hud.civicVisible,"Successful proclamation left its form open");

    // Simple amounts stay at the clicked world object in a context submenu.
    std::vector<yonder::ContextAction> options;
    for(uint16_t action:{2213,2214,2211}) {
        options={{action,0,action==2213?"Mint coins":action==2214?"Offer for sale":"Proclaim sales tax"}};
        hud.menuAll=&options;hud.contextTarget=token;hud.menuX=20;hud.menuY=30;hud.openMenuPopup=true;
        frame();frame();
        auto* root=ImGui::GetCurrentContext()->OpenPopupStack[0].Window;
        const auto& style=ImGui::GetStyle();
        const ImVec2 entry(root->Pos.x+30,root->Pos.y+style.WindowPadding.y+ImGui::GetFontSize()/2);
        frame(entry);frame(entry,true);frame(entry);
        for(int i=0;i<30;++i)frame(entry);
        require(ImGui::GetCurrentContext()->OpenPopupStack.Size==2,"Civic quantity submenu did not open");
        hud.civicInlineAmount=action==2211?7:37;frame(entry);
        auto* menu=ImGui::GetCurrentContext()->OpenPopupStack[1].Window;
        const ImVec2 submit(menu->Pos.x+style.WindowPadding.x+20,menu->Pos.y+menu->Size.y-style.WindowPadding.y-ImGui::GetFontSize()/2);
        requests.clear();frame(submit);frame(submit,true);frame(submit);
        require(requests.size()==1 && requests[0].action==action && yonder::sameContextTarget(requests[0].target,token),"Context quantity lost its world target");
        require(action==2214?requests[0].text=="37":requests[0].arg==uint64_t(action==2211?7:37),"Context amount was lost");
        require(!hud.civicVisible && ImGui::GetCurrentContext()->OpenPopupStack.Size==0,"Quantity action opened a separate crafting window or left its submenu open");
    }
    hud.menuAll=nullptr;

    const yonder::ContextTarget writ{6,0,0,0,700};
    hud.openCivic(2200,writ);frame();
    response.kind=yonder::Incoming::Kind::CivicState;response.civicAction=0;response.civicTarget={};response.text="Background arrival";
    hud.receiveCivic(response);require(!hud.civicReady && hud.civicSummary.empty(),"Background arrival replaced charter records");
    response.civicAction=2200;response.civicTarget=writ;response.text="Linked charter";
    hud.equipment.actor=123;
    response.civicRecords={{1,0,800,0,100,100,10,"Alderbrook","Leader: Rowan"},
        {4,0,123,800,0,0,0,"Rowan","Alignment: 10 | Lawful\nCourt participation: 1"}};
    hud.receiveCivic(response);frame();
    require(rendered.find("Alderbrook")!=std::string::npos && rendered.find("Request membership")==std::string::npos &&
        rendered.find("Build at your position")==std::string::npos,"Charter is missing its linked settlement or exposes management actions");
    require(ImGui::FindWindowByName("Settlement management")==nullptr,"Tabbed settlement manager still exists");
    auto* charter=ImGui::FindWindowByName("Charter###civic-context");
    charter->StateStorage.SetBool(charter->GetID("Your standing"),true);frame();
    require(rendered.find("Alignment: 10 | Lawful")!=std::string::npos && rendered.find("Court participation: 1")!=std::string::npos,
        "Charter lost the reader's alignment and history");
    io.DisplaySize.x=320;frame();frame();
    require(ImGui::FindWindowByName("Charter###civic-context")->Size.x<=320,"Charter exceeds a narrow display");
    io.DisplaySize.x=1280;

    const yonder::ContextTarget tile{1,57,61,0,0};
    hud.openCivic(2201,tile);hud.civicX=2;hud.civicY=3;frame();frame();
    require(rendered.find("selected tile (57, 61)")!=std::string::npos,"Founding preview followed the player instead of the selected tile");
    requests.clear();finish("Found settlement###civic-context");
    require(requests.size()==1 && requests[0].action==2201 && yonder::sameContextTarget(requests[0].target,tile),"Founding submitted at a different tile");

    const yonder::ContextTarget table{4,0,0,0,900};
    hud.openCivic(2219,table);frame();frame();
    require(ImGui::FindWindowByName("Hold court###civic-context")->Size.x<500,"Court form grew into a manager");
    hud.openCivic(2235,{4,0,0,0,901});frame();frame();
    response.kind=yonder::Incoming::Kind::CivicState;response.civicAction=2235;response.civicTarget=hud.civicTarget;
    response.civicRecords.clear();response.text="Showing 256 applications; accept and refresh to see more.";
    hud.receiveCivic(response);frame();
    require(rendered.find("Showing 256 applications")!=std::string::npos,"Applications hid the server's truncated-list notice");
    hud.civicPending=true;hud.civicPendingAction=2206;
    response.kind=yonder::Incoming::Kind::CommandResult;response.civicAction=2206;response.civicTarget=hud.civicTarget;response.commandStatus=1;
    hud.receiveCivic(response);
    require(hud.civicVisible && !hud.civicPending && hud.civicRefresh,"Accepted application did not refresh the local list");
    hud.openCivic(2218,{4,0,0,0,902});frame();
    response.kind=yonder::Incoming::Kind::CivicState;response.civicAction=2200;response.civicTarget=hud.civicTarget;
    response.text="Showing the first 256 grant recipients.";hud.receiveCivic(response);frame();
    require(rendered.find("Showing the first 256 grant recipients")!=std::string::npos,"Grant form hid the server's truncated-list notice");
    ImGui::DestroyContext();
    std::cout<<"PASS contextual civic forms, physical target retention, scoped replies and compact charter\n";
}
