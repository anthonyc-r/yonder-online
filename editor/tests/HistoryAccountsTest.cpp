#include "History.hpp"
#include "MapFile.hpp"

#ifdef NDEBUG
#undef NDEBUG
#endif
#include <algorithm>
#include <array>
#include <cassert>
#include <iostream>
#include <regex>
#include <set>

namespace {
Corner land(int, int) { return {200, 0, 180}; }

void verifyAccounts(const WorldHistory &history, std::array<bool, 8> &kinds,
                    std::set<std::string> &situations) {
    const std::regex writtenYear("year ([0-9]+)");
    for (const auto &relic : history.relics) {
        if (relic.kind > 1) continue;
        const auto &site = history.sites.at(relic.site - 1);
        kinds[site.kind] = true;
        const auto event = std::find_if(history.events.begin(), history.events.end(), [&](const auto &candidate) {
            return candidate.id == relic.event;
        });
        assert(event != history.events.end());
        assert(relic.text.size() <= 2000);
        assert(relic.text.find(site.name + ", year ") == 0);
        assert(relic.text.find("Set down in") == std::string::npos);
        assert(relic.text.find("set down this account") == std::string::npos);
        assert(relic.text.find("was founded in") == std::string::npos);
        for (const auto &age : history.ages)
            assert(relic.text.find(age.name) == std::string::npos);
        // Reading a page must never reveal a future date or include the
        // omniscient summaries intended only for the world history archive.
        for (auto at = std::sregex_iterator(relic.text.begin(), relic.text.end(), writtenYear);
             at != std::sregex_iterator(); ++at) {
            const auto year = unsigned(std::stoul((*at)[1]));
            assert(year >= site.founded && year <= event->year);
        }
        for (const auto &summary : history.events) if (summary.site == site.id)
            assert(relic.text.find(summary.text) == std::string::npos);

        const auto signature = relic.text.substr(relic.text.rfind("\n\n") + 2);
        assert(signature.find(", ") != std::string::npos);
        assert(signature.back() == '.');
        if (relic.kind == 0) {
            const auto letter = std::find_if(history.relics.begin(), history.relics.end(), [&](const auto &candidate) {
                return candidate.site == site.id && candidate.kind == 1;
            });
            assert(letter != history.relics.end());
            assert(letter->text.find(signature) != std::string::npos);
            assert(relic.text.find("\n\nyear " + std::to_string(event->year) + "\n\n") != std::string::npos);
        } else {
            assert(relic.text.find("Please keep this with the household papers.") != std::string::npos);
            // These belong to the final departure, eight years after the
            // crisis. They must not leak into the earlier correspondence.
            assert(relic.text.find("We leave today") == std::string::npos);
            assert(relic.text.find("Our last shift is over") == std::string::npos);
            assert(relic.text.find("I have closed the rent roll") == std::string::npos);
            for (const auto *situation : {"We are rebuilding", "have come for", "lost two harvests",
                                          "wagons take the other road", "Water has reached",
                                          "heirs are still disputing"})
                if (relic.text.find(situation) != std::string::npos) situations.insert(situation);
        }
    }
}
} // namespace

int main() {
    HistoryParams params;
    params.seed = 74021;
    params.siteCount = 48;
    auto baseline = generateHistory(512, 512, 256, 256, params, land);
    for (auto &relic : baseline.relics) if (relic.kind <= 1) relic.text = "Document text";
    uint64_t hash = 14695981039346656037ull;
    for (const auto byte : encodeHistory(baseline, 512, 512)) hash = (hash ^ byte) * 1099511628211ull;
    // Captured from the original generator with only document bodies removed.
    // Editing prose must preserve geography, events, authors and relic damage.
    assert(hash == 5821295297056131946ull);

    std::array<bool, 8> kinds{};
    std::set<std::string> situations;
    for (unsigned seed = 0; seed < 16; ++seed) {
        params.seed = seed;
        const auto history = generateHistory(512, 512, 256, 256, params, land);
        verifyAccounts(history, kinds, situations);
        encodeHistory(history, 512, 512);
    }
    assert(std::all_of(kinds.begin(), kinds.end(), [](bool present) { return present; }));
    assert(situations.size() == 6);
    std::cout << "Authored history accounts, contemporary dates and unchanged world history verified\n";
}
