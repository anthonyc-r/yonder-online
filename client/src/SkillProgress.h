#pragma once
#include "Protocol.h"
#include <cmath>
#include <string>
#include <vector>
namespace yonder {
inline std::vector<std::string> skillMilestones(const Skills& before, const Skills& after) {
    const struct {const char* name; float Skills::*value;} skills[] = {
        {"Animal Husbandry", &Skills::animalHusbandry},
        {"Blacksmithing", &Skills::blacksmithing},
        {"Clothmaking", &Skills::clothmaking},
        {"Leatherworking", &Skills::leatherworking},
        {"Strength", &Skills::strength},
        {"Writing", &Skills::writing},
        {"Lockpicking", &Skills::lockpicking},
        {"Goldsmithing", &Skills::goldsmithing},
        {"Butchering", &Skills::butchering},
        {"Carpentry", &Skills::carpentry},
        {"Climbing", &Skills::climbing},
        {"Construction", &Skills::construction},
        {"Defence", &Skills::defence},
        {"Digging", &Skills::digging},
        {"Farming", &Skills::farming},
        {"Fishing", &Skills::fishing},
        {"Foraging", &Skills::foraging},
        {"Gardening", &Skills::gardening},
        {"Hunting", &Skills::hunting},
        {"Lawkeeper", &Skills::lawkeeper},
        {"Masonry", &Skills::masonry},
        {"Mind", &Skills::mind},
        {"Mining", &Skills::mining},
        {"Paving", &Skills::paving},
        {"Pottery", &Skills::pottery},
        {"Prospecting", &Skills::prospecting},
        {"Repair", &Skills::repair},
        {"Rope making", &Skills::ropeMaking},
        {"Swimming", &Skills::swimming},
        {"Weaponry", &Skills::weaponry},
        {"Weaving", &Skills::weaving},
        {"Woodcutting", &Skills::woodcutting},
    };
    std::vector<std::string> messages;
    for (const auto& skill : skills) {
        const int oldLevel = int(std::floor(before.*skill.value));
        const int newLevel = int(std::floor(after.*skill.value));
        if (newLevel > oldLevel)
            messages.push_back(std::string(skill.name) + " increased to " + std::to_string(newLevel) + ".");
    }
    return messages;
}
}
