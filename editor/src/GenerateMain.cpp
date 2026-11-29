#include "LargeGenerate.hpp"
#include "HistoryTerrain.hpp"
#include <chrono>
#include <cstdio>
#include <future>
#include <cstdlib>
#include <limits>
#include <stdexcept>
#include <string>

int main(int argc,char **argv) {
    if(argc<2) {std::fprintf(stderr,"Usage: yonder_map_generator OUTPUT.ymap [WIDTH=32000 HEIGHT=32000 TERRAIN_SEED=1] [--history HISTORY_SEED [SITES|auto] | --history-from ASSET] [--save-history ASSET] [--history-only]\nHistory defaults to a density based on map area when SITES is omitted or auto.\n");return 1;}
    auto number=[](const char *text,uint64_t max){char *end=nullptr;const auto n=std::strtoull(text,&end,10);if(end==text||*end||n>max||*text=='-')throw std::runtime_error("Invalid numeric argument");return n;};
    try {
        int at=2;auto positional=[&](uint64_t fallback,uint64_t max){return at<argc && argv[at][0]!='-'?number(argv[at++],max):fallback;};
        const auto w=uint16_t(positional(32000,kLargeMapMaxSize)),h=uint16_t(positional(32000,kLargeMapMaxSize));
        GenParams p;p.seed=uint32_t(positional(1,std::numeric_limits<uint32_t>::max()));
        HistoryParams history;bool generate=false,historyOnly=false;std::string historyFrom,historySave;
        while(at<argc) {
            const std::string option=argv[at++];
            auto argument=[&](){if(at>=argc)throw std::runtime_error("Missing option argument");return argv[at++];};
            if(option=="--history") {
                generate=true;history.seed=uint32_t(number(argument(),UINT32_MAX));history.siteCount=0;
                if(at<argc && argv[at][0]!='-') {
                    const std::string sites=argument();
                    if(sites!="auto")history.siteCount=unsigned(number(sites.c_str(),kMaxHistorySites));
                }
            }
            else if(option=="--history-from")historyFrom=argument();
            else if(option=="--save-history")historySave=argument();
            else if(option=="--history-only")historyOnly=true;
            else throw std::runtime_error("Unknown generation option: "+option);
        }
        if(generate && !historyFrom.empty())throw std::runtime_error("Choose generated history or a saved asset.");
        if(historyOnly && historySave.empty())throw std::runtime_error("--history-only requires --save-history ASSET.");
        const auto begin=std::chrono::steady_clock::now();
        auto preview=generateLargePreview(w,h,p);
        if(generate)generateLargeHistory(preview,w,h,p,history);
        else if(!historyFrom.empty())applyLargeHistory(preview,w,h,p,loadHistoryAsset(historyFrom,w,h));
        if(!historySave.empty()) {
            if(!preview.history)throw std::runtime_error("Choose --history or --history-from before saving history.");
            saveHistoryAsset(historySave,*preview.history,w,h);
            writeHistoryChronicle(historySave+".txt",*preview.history);
        }
        if(preview.history)std::printf("Fixed history: %zu sites, %zu events, %zu documents and named relics across %u years.\n",preview.history->sites.size(),preview.history->events.size(),preview.history->relics.size(),preview.history->present);
        if(historyOnly)return 0;
        std::printf("Preview %ux%u ready in %.2f s; exporting %ux%u (%.2f x %.2f km)\n",preview.width,preview.height,std::chrono::duration<double>(std::chrono::steady_clock::now()-begin).count(),w,h,w*.004,h*.004);std::fflush(stdout);
        LargeMapProgress progress;
        auto job=std::async(std::launch::async,[&]{return exportLargeMap(argv[1],w,h,preview,p,&progress);});
        while(job.wait_for(std::chrono::seconds(5))!=std::future_status::ready) {std::printf("Export %.1f%%\n",100.*progress.rows.load()/h);std::fflush(stdout);}
        const auto result=job.get();
        if(!result.error.empty()){std::fprintf(stderr,"%s\n",result.error.c_str());return 1;}
        std::printf("Saved %llu bytes, %u trees in %.2f s. Spawn (%.1f, %.1f), essential resources %s.\n",static_cast<unsigned long long>(result.bytes),result.trees,std::chrono::duration<double>(std::chrono::steady_clock::now()-begin).count(),result.spawnX,result.spawnY,result.essentials?"verified":"incomplete");
        return 0;
    }catch(const std::exception &e){std::fprintf(stderr,"%s\n",e.what());return 1;}
}
