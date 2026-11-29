#include "NetClient.h"
#include <chrono>
#include <thread>
#include <iostream>
#include <cstdlib>
using namespace yonder;
static void check(bool value, int line) { if(!value) {std::cerr<<"Client recovery assertion failed at line "<<line<<std::endl;std::exit(1);} }
#define require(value) check((value), __LINE__)
int main(int argc,char** argv) {
    require(argc==2); NetClient client; const auto port=uint16_t(std::stoi(argv[1]));
    auto login=[&] {require(client.connectTo("127.0.0.1",port));require(client.sendBytes(encodeHandshake(kProtocolVersion)));require(client.sendBytes(encodeLogin("cpp_recovery","fixture")));};
    auto wait=[&](bool replay) {
        bool inventory=false,revision=false,result=!replay;
        const auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(5);
        while(std::chrono::steady_clock::now()<deadline) {
            std::vector<Incoming> messages; require(client.poll(messages));
            for(const auto& m:messages) {
                if(m.kind==Incoming::Kind::LoginFail || m.kind==Incoming::Kind::Error) {
                    std::cerr << "Recovery server error: " << m.text << std::endl;
                    std::exit(1);
                }
                if(m.kind==Incoming::Kind::Inventory) {require(m.inventory.size()==(replay?1:2));inventory=true;}
                if(m.kind==Incoming::Kind::CommandRevision) revision=true;
                if(m.kind==Incoming::Kind::CommandResult) {require(m.commandStatus==1);result=true;}
            }
            if(inventory && revision && result) return;
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
        }
        require(false);
    };
    login();wait(false);require(client.sendBytes(encodeEmpty(6)));
    // The fixture waits for PostgreSQL to contain the result before allowing
    // close. No polling here: the real client's command acknowledgement is lost.
    std::cout<<"DROPPED"<<std::endl;std::string resume;std::getline(std::cin,resume);require(resume=="reconnect");
    client.close();login();wait(true);client.close();
    std::cout<<"PASS real C++ client PostgreSQL recovery with lost acknowledgement"<<std::endl;
}
