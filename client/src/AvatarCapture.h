#pragma once
#include <cmath>
#include <deque>
#include <iomanip>
#include <istream>
#include <set>
#include <sstream>
#include <stdexcept>
#include <string>

struct AvatarCapture {
    int scene=9;
    std::string outfit,clip,path;
    float seconds=-1;
    unsigned frames=6;
};

// One line per case: scene outfit clip seconds settling_frames "output.bmp".
// The renderer and asset cache stay resident for the entire queue.
inline std::deque<AvatarCapture> readAvatarCaptures(std::istream& input) {
    std::deque<AvatarCapture> result;std::set<std::string> paths;std::string line;
    const std::set<std::string> outfits={"mixed","clothing","padded","leather","chainmail","plate","trial-paired","fitted","fitted-linen","base","goldsmith","goldsmith-armored"};
    const std::set<std::string> clips={"idle","walk","run","attack","swim_idle","swim","die","craft"};
    while(std::getline(input,line)) {
        if(line.empty())continue;
        AvatarCapture row;std::istringstream in(line);std::string trailing;
        if(!(in>>row.scene>>row.outfit>>row.clip>>row.seconds>>row.frames>>std::quoted(row.path)) || (in>>trailing) ||
           (row.scene!=9 && row.scene!=10 && row.scene!=11) || !outfits.count(row.outfit) || !clips.count(row.clip) ||
           !std::isfinite(row.seconds) || row.seconds < -1 || row.frames<6 || row.frames>10000000 ||
           row.path.empty() || !paths.insert(row.path).second || result.size()>=4096)
            throw std::runtime_error("Invalid avatar capture manifest row");
        result.push_back(std::move(row));
    }
    if(result.empty())throw std::runtime_error("Avatar capture manifest is empty");
    return result;
}
