#include "History.hpp"
#include "MapFile.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <numeric>
#include <stdexcept>
#include <unordered_map>

namespace {
// Specified integer arithmetic makes a seed portable across standard libraries.
class Random {
    uint32_t state;
public:
    explicit Random(uint32_t seed) : state(seed ^ 0xa3c59ac3u) {}
    uint32_t next() {
        state += 0x9e3779b9u;
        uint32_t z = state;
        z = (z ^ (z >> 16)) * 0x21f0aaadu;
        z = (z ^ (z >> 15)) * 0x735a2d97u;
        return z ^ (z >> 15);
    }
    unsigned between(unsigned low, unsigned high) {
        return low + unsigned((uint64_t(next()) * (uint64_t(high) - low + 1)) >> 32);
    }
};

constexpr std::array<const char *, 24> roots{{
    "Alder", "Briar", "Cinder", "Dun", "Elder", "Fox", "Grey", "Harrow",
    "Ivy", "Juniper", "Kestrel", "Lark", "Mallow", "Nettle", "Oak", "Pale",
    "Raven", "Sedge", "Thorn", "Umber", "Vale", "Willow", "Yew", "Barrow"
}};
constexpr std::array<const char *, 24> endings{{
    "mere", "wick", "fall", "combe", "marsh", "stone", "watch", "hollow",
    "ford", "stead", "brook", "crest", "cross", "well", "heath", "den",
    "bridge", "burn", "scar", "hill", "grove", "gate", "field", "wold"
}};
constexpr std::array<const char *, 24> firstNames{{
    "Avel", "Bran", "Cora", "Dena", "Eren", "Fara", "Garen", "Hesta",
    "Iven", "Jora", "Kelan", "Lysa", "Maren", "Neri", "Oren", "Pera",
    "Ruan", "Sela", "Tavin", "Una", "Veya", "Wren", "Yara", "Zeren"
}};
constexpr std::array<const char *, 16> lastNames{{
    "Ash", "Bale", "Cairn", "Dale", "Elm", "Flint", "Gorse", "Hale",
    "Ire", "Keen", "Low", "Moss", "Reed", "Rusk", "Vale", "Wold"
}};

struct Culture {
    const char *name, *custom, *customDetail, *commodity, *labor;
};
constexpr std::array<Culture, 8> cultures{{
    {"Hearth clans", "the empty bowl", "leave a bowl at supper for travelers who have no kin", "barley", "ploughhand"},
    {"Roadbound families", "the knotted road", "knot a blue cord for each family sheltered through winter", "dyed wool", "weaver"},
    {"Stone covenant", "the witness stone", "carve the names of workers beneath a lord's foundation stone", "dressed stone", "stonecutter"},
    {"Lantern fellowship", "the unpriced loaf", "give the first loaf of every baking to whoever asks", "rye", "miller"},
    {"Copper houses", "the broken coin", "break a copper coin between two households when a debt is forgiven", "copper", "ore washer"},
    {"Orchard kin", "the grafting day", "graft a branch from the old home onto each newly planted orchard", "dried apples", "orchard keeper"},
    {"Reed charter towns", "the common ledger", "read the year's taxes aloud so even those who cannot write may object", "linen", "tenant farmer"},
    {"Ember marches", "the shared ember", "carry a coal from a neighbor's fire when founding a new hearth", "charcoal", "charcoal burner"}
}};
struct People {
    Culture culture;
    std::string ruler, worker;
};

std::string person(Random &rng) {
    return std::string(firstNames[rng.between(0, firstNames.size() - 1)]) + " " +
           lastNames[rng.between(0, lastNames.size() - 1)];
}

std::string date(unsigned year) { return "year " + std::to_string(year); }

const char *siteWord(unsigned kind) {
    constexpr const char *words[] = {"hamlet", "town", "castle", "monastery", "mine", "farm", "city", "outpost"};
    return words[kind];
}

std::string foundationPurpose(unsigned kind, const People &people) {
    switch (kind) {
    case 0: return "Six households raised a common hearth and divided strips of land by lot.";
    case 1: return "A market court and storehouses gathered the scattered farms into a chartered town.";
    case 2: return "The warlord " + people.ruler + " ordered a curtain wall and a keep to command the surrounding holdings. Tenant families owed six weeks of unpaid stone hauling.";
    case 3: return "A small religious community laid out a cloister and kept copies of harvest accounts beside its books of prayer.";
    case 4: return "Miners cut a shaft below a timber headframe; their first ledger counted rope, lamp oil, and bread before it counted ore.";
    case 6: return "A city charter joined market wards, workshops, and crowded streets around a public square. The wealthy paid for stone houses; laborers built close to their places of work.";
    case 7: return "A watch post and a keeper's cottage marked the road. Travelers paid a small toll for a guarded hearth and shelter for the night.";
    default: return "A tenant household raised a cottage, a grain shed, and fences on land claimed by " + people.ruler + ".";
    }
}

bool separated(const HistorySite &a, const HistorySite &b, int gap) {
    return int(a.x) + a.w + gap <= b.x || int(b.x) + b.w + gap <= a.x ||
           int(a.y) + a.h + gap <= b.y || int(b.y) + b.h + gap <= a.y;
}

class SiteIndex {
    static constexpr int cellSize = 64;
    int gap;
    std::unordered_map<uint32_t, std::vector<size_t>> cells;
    static uint32_t key(int x, int y) { return uint32_t(y) * 1024u + uint32_t(x); }
public:
    explicit SiteIndex(int minimumGap = 4) : gap(minimumGap) {}
    bool fits(const HistorySite &site, const std::vector<HistorySite> &placed) const {
        const int x0 = std::max(0, int(site.x) - gap) / cellSize;
        const int y0 = std::max(0, int(site.y) - gap) / cellSize;
        const int x1 = (int(site.x) + site.w + gap) / cellSize;
        const int y1 = (int(site.y) + site.h + gap) / cellSize;
        for (int y = y0; y <= y1; ++y) for (int x = x0; x <= x1; ++x) {
            const auto bucket = cells.find(key(x, y));
            if (bucket == cells.end()) continue;
            for (const auto index : bucket->second) if (!separated(site, placed[index], gap)) return false;
        }
        return true;
    }
    void insert(const HistorySite &site, size_t index) {
        for (int y = site.y / cellSize; y <= (int(site.y) + site.h) / cellSize; ++y)
            for (int x = site.x / cellSize; x <= (int(site.x) + site.w) / cellSize; ++x)
                cells[key(x, y)].push_back(index);
    }
};

struct ClusterCenter { int x, y; };

bool place(HistorySite &site, uint16_t width, uint16_t height, float spawnX, float spawnY,
           int relief, unsigned attempts, Random &rng, const std::vector<HistorySite> &placed,
           const SiteIndex &index, const ClusterCenter *cluster,
           const std::function<Corner(int, int)> &sample) {
    if (site.w + 2 >= width || site.h + 2 >= height) return false;
    for (unsigned attempt = 0; attempt < attempts; ++attempt) {
        if (cluster && attempt < attempts * 3 / 4) {
            const int dx = int(rng.between(0, 800)) - 400;
            const int dy = int(rng.between(0, 800)) - 400;
            const int distanceSquared = dx * dx + dy * dy;
            if (distanceSquared < 100 * 100 || distanceSquared > 400 * 400) continue;
            const int x = cluster->x + dx - site.w / 2, y = cluster->y + dy - site.h / 2;
            if (x < 1 || y < 1 || x + site.w >= width || y + site.h >= height) continue;
            site.x = uint16_t(x);
            site.y = uint16_t(y);
        } else {
            site.x = uint16_t(rng.between(1, unsigned(width) - site.w - 1));
            site.y = uint16_t(rng.between(1, unsigned(height) - site.h - 1));
        }
        const double nearX = std::clamp(double(spawnX), double(site.x), double(site.x + site.w));
        const double nearY = std::clamp(double(spawnY), double(site.y), double(site.y + site.h));
        if (std::hypot(nearX - spawnX, nearY - spawnY) <= 24.0) continue;
        if (!index.fits(site, placed)) continue;

        int32_t low = std::numeric_limits<int32_t>::max(), high = std::numeric_limits<int32_t>::min();
        int64_t sum = 0;
        bool suitable = true;
        for (int y = site.y; suitable && y <= site.y + site.h; ++y) {
            for (int x = site.x; x <= site.x + site.w; ++x) {
                const Corner corner = sample(x, y);
                const int32_t elevation = corner.height;
                low = std::min(low, elevation);
                high = std::max(high, elevation);
                if (elevation <= 10 || corner.material == 15 || int64_t(high) - low > relief) {
                    suitable = false;
                    break;
                }
                sum += elevation;
            }
        }
        if (suitable) {
            site.elevation = int32_t(sum / ((site.w + 1) * (site.h + 1)));
            return true;
        }
    }
    return false;
}

uint32_t addEvent(WorldHistory &history, const HistorySite &site, unsigned year, unsigned kind,
                  const std::string &text, uint16_t other = 0) {
    HistoryEvent event;
    event.id = uint32_t(history.events.size() + 1);
    event.year = uint16_t(year);
    event.polity = site.polity;
    event.other = other;
    event.kind = uint8_t(kind);
    event.site = site.id;
    event.text = text;
    history.events.push_back(event);
    return event.id;
}

uint16_t contemporary(const WorldHistory &history, const HistorySite &site, unsigned year,
                       Random &rng) {
    std::vector<uint16_t> choices;
    for (const auto &polity : history.polities)
        if (polity.id != site.polity && polity.founded <= year &&
            (polity.fallen == 0 || polity.fallen >= year)) choices.push_back(polity.id);
    return choices.empty() ? 0 : choices[rng.between(0, choices.size() - 1)];
}

void addRelic(WorldHistory &history, const HistorySite &site, uint32_t eventId, unsigned kind,
              std::string name, std::string text, Random &rng) {
    HistoryRelic relic;
    relic.id = uint32_t(history.relics.size() + 1);
    relic.site = site.id;
    relic.event = eventId;
    relic.kind = uint8_t(kind);
    relic.x = uint16_t(site.x + rng.between(1, site.w - 2));
    relic.y = uint16_t(site.y + rng.between(1, site.h - 2));
    relic.damage = uint8_t(std::clamp(100 - int(site.condition) + int(rng.between(0, 14)) - 7, 0, 95));
    relic.name = std::move(name);
    relic.text = std::move(text);
    history.relics.push_back(std::move(relic));
}

void tellSite(WorldHistory &history, HistorySite &site, const std::vector<People> &people,
              Random &rng) {
    const auto &polity = history.polities[site.polity - 1];
    auto folk = people[site.polity - 1];
    folk.ruler = person(rng);
    folk.worker = person(rng);
    auto founders = folk;
    founders.ruler = person(rng);
    founders.worker = person(rng);
    const unsigned end = site.abandoned ? site.abandoned : history.present - rng.between(1, 8);
    const unsigned middle = site.founded + (end - site.founded) / 2;
    const unsigned crisisYear = std::max<unsigned>(middle, end - std::min(8u, end - middle));
    const unsigned cause = rng.between(0, 3); // Siege, hunger, migration, exhausted enterprise.
    const auto opening = site.name + " was founded in " + date(site.founded) + " under " +
                         polity.name + ". " + foundationPurpose(site.kind, founders);
    const uint32_t foundingEvent = addEvent(history, site, site.founded, 0, opening);

    std::string inherited;
    for (const auto &old : history.sites) {
        if (old.id != site.id && old.abandoned && old.abandoned + 12 < site.founded) {
            inherited = " Grandmother said our kin came here from " + old.name +
                        ". She used the names of their lost fields for ours, and kept their old tools beside the hearth.";
            break;
        }
    }

    const uint16_t partner = contemporary(history, site, middle, rng);
    std::string exchange;
    unsigned middleKind = 5;
    if (partner) {
        exchange = "In " + date(middle) + ", " + site.name + " agreed to supply " + folk.culture.commodity +
                   " to " + history.polities[partner - 1].name +
                   ". The agreement fixed the measure of a sack and set aside a portion for widowed households.";
        middleKind = 1;
    } else {
        exchange = "In " + date(middle) + ", the households of " + site.name + " recorded " +
                   folk.culture.custom + ": they would " + folk.culture.customDetail + ".";
    }
    const uint32_t exchangeEvent = addEvent(history, site, middle, middleKind, exchange, partner);

    uint16_t rival = 0;
    unsigned crisisKind = 5;
    std::string crisis, ending;
    if (!site.abandoned) {
        crisis = "In " + date(crisisYear) + ", the people of " + site.name +
                 " repaired their old buildings with reused stone. " + folk.worker +
                 " demanded that the repair account name the laborers as well as the patrons.";
        ending = "The surviving household roll was renewed in " + date(end) +
                 ". The local custom remained " + std::string(folk.culture.custom) + ".";
    } else if (cause == 0) {
        rival = contemporary(history, site, crisisYear, rng);
        crisisKind = 2;
        crisis = "In " + date(crisisYear) + ", " +
                 (rival ? "soldiers of " + history.polities[rival - 1].name : "a rival household of " + polity.name) +
                 " fought " + folk.ruler + " for the stores at " + site.name +
                 ". Roof timbers burned and families hid seed grain beneath the floors.";
        ending = "The last households left in " + date(end) +
                 "; no lord paid to rebuild the burned roofs.";
    } else if (cause == 1) {
        crisisKind = 3;
        crisis = "In " + date(crisisYear) + ", two failed harvests emptied the stores of " + site.name +
                 ". " + folk.ruler + " still demanded the old levy, while " + folk.worker +
                 " recorded the names of neighbors sharing their last flour.";
        ending = "In " + date(end) + ", the surviving families carried their seed and household books away.";
    } else if (cause == 2) {
        crisisKind = 4;
        crisis = "In " + date(crisisYear) + ", the trading road passed " + site.name +
                 " by. Families dismantled their sheds for timber and left together in search of rented land.";
        ending = "The final rent roll closed in " + date(end) +
                 ". They took their hearth customs with them and left the heavier tools behind.";
    } else {
        crisisKind = site.kind == 4 ? 4 : 3;
        crisis = "In " + date(crisisYear) + ", " +
                 (site.kind == 4 ? "the lower workings at " + site.name + " flooded after the profitable seam thinned" :
                  "a dispute over inheritance at " + site.name + " left the stores locked through the sowing season") +
                 ". " + folk.worker + " wrote that a household could endure a poor year, but not an absent wage.";
        ending = "Work ceased in " + date(end) + "; the doors were barred, and no household returned to keep them.";
    }
    const uint32_t crisisEvent = addEvent(history, site, crisisYear, crisisKind, crisis, rival);
    const uint32_t finalEvent = addEvent(history, site, end, site.abandoned ? 6 : 5,
                                        site.name + ": " + ending);
    const unsigned yearsEmpty = site.abandoned ? history.present - site.abandoned : 0;
    const unsigned weathering = site.kind == 4 ? yearsEmpty / 32 :
                                (site.kind == 2 || site.kind == 3 || site.kind == 6 ? yearsEmpty / 24 : yearsEmpty / 17);
    const int destruction = site.abandoned ? (cause == 0 ? 30 : cause == 2 ? 20 : 12) : 0;
    site.condition = uint8_t(std::clamp(97 - int(weathering) - destruction - int(rng.between(0, 10)), 3, 100));

    // Archive summaries above describe the simulated events. Readable pages are
    // written by a person living through them, without an editor's introduction.
    // Selecting prose by site kind consumes no randomness: revising these pages
    // must not move settlements, change their past, or reroll the relics.
    std::string daily;
    switch (site.kind) {
    case 0: daily = "The common hearth smoked again tonight. I have patched the chimney twice, but nobody remembers whose turn comes after mine. The children took their bowls outside and made a feast of it."; break;
    case 1: daily = "I checked the market measures this morning. The grain seller's scoop was sound; the cloth seller and I are still arguing over a thumb's width. I have put the disputed cord in the chest so it cannot shrink overnight."; break;
    case 2: daily = "I counted another cart of stone at the gate. The steward calls our six weeks of hauling a duty. I call it six weeks away from my own work. He has promised to enter our names beneath the lord's on the repair roll."; break;
    case 3: daily = "I mended the cover of the harvest book with a scrap from an old prayer binding. There is room for one more column of figures. The kitchen asked for a fresh book, but I would rather spend the money on flour."; break;
    case 4: daily = "I counted the ropes before the first descent: two sound, one frayed at the splice. I have charged bread and lamp oil to the common purse. The overseer wants the ore weighed first. He can try working below on an empty stomach."; break;
    case 6: daily = "The market bell woke me before light. A cart had wedged itself between the workshops, and half the ward came out to advise the driver. By breakfast everyone claimed to have moved it. I shall remember who actually put a shoulder to the wheel."; break;
    case 7: daily = "Two carts stopped at the post before sunset. I entered their tolls and gave the drivers the dry side of the hearth. The latch needs a new peg. Until someone brings one, a loop of cord will have to keep the door shut."; break;
    default: daily = "I patched the grain shed after supper. We have set aside the sound seed and marked the sacks with twine. The hens have found another way through the fence; tomorrow the children can show me where."; break;
    }

    const std::string memory = std::string("I copied the oldest roll before its binding gave way. It dates our first ") +
        siteWord(site.kind) + " to " + date(site.founded) + ", under " + polity.name + "." + inherited;
    const std::string rememberedExchange = partner ?
        "The agreement of " + date(middle) + " says we owe " + folk.culture.commodity + " to " +
            history.polities[partner - 1].name +
            ". I checked the clause about a full sack: the widowed households have a share before anything leaves the store." :
        "Our household roll of " + date(middle) + " records " + folk.culture.custom +
            ". I learned it at my mother's table: we " + folk.culture.customDetail + ".";

    std::string witnessed, lastEntry;
    if (!site.abandoned) {
        witnessed = "We are rebuilding with stone from the old walls. I asked the steward to write the laborers' names beside the patrons'. He says the margin is too narrow. I told him to use another sheet.";
        lastEntry = "I have renewed the household roll. There are children to add and old names I cannot yet bring myself to cross out. The patched roof held through last night's rain.";
    } else if (cause == 0) {
        witnessed = (rival ? "Soldiers of " + history.polities[rival - 1].name : "Soldiers from a rival household") +
            " have come for " + folk.ruler + "'s stores. I saw the roof timbers catch. We hid seed grain beneath the floor before the smoke drove us out. The lord calls the storehouse his inheritance. My mother calls it the winter.";
        lastEntry = "We leave today. Nobody has paid to mend the burned roofs, and I cannot ask the children to sleep under them another winter. I have packed what we can carry. The heaviest things must stay.";
    } else if (cause == 1) {
        witnessed = "We have lost two harvests, and " + folk.ruler +
            " still wants the old levy. I have begun a list of neighbors who share their flour. The rent is written in a steady hand. The tally of our meals is not.";
        lastEntry = "We leave with our seed and the household books today. I divided the last flour with the neighbors. If we find land to rent, I mean to send word to everyone who opened a door to us.";
    } else if (cause == 2) {
        witnessed = "The wagons take the other road now. I waited by the stores until dusk and sold nothing. The neighbors are taking their sheds apart; good timber may buy a little rented land elsewhere. We have agreed to travel together.";
        lastEntry = "I have closed the rent roll. We leave together in the morning, with timber on the carts and the heavier tools left behind. I cannot take the hearth, but I can teach the children what we did around it.";
    } else if (site.kind == 4) {
        witnessed = "Water has reached the lower workings. The profitable seam was thin enough before this, and the overseer will pay nobody to pump. I can endure a poor year. I cannot feed a household on an absent wage.";
        lastEntry = "Our last shift is over. We have barred the doors and coiled the sound rope. I leave this ledger in the chest: let whoever opens the mine next see what the work cost us.";
    } else {
        witnessed = "The heirs are still disputing the stores, and the doors remain locked. We have lost the sowing season waiting for their answer. I can endure a poor year. I cannot feed a household on an absent wage.";
        lastEntry = "We have stopped work and barred the doors. None of us can afford to stay and watch an empty store. I leave this book with the tools; perhaps someone will settle the inheritance before the roof goes.";
    }

    const std::string signature = "\n\n" + folk.worker + ", " + folk.culture.labor + ".";
    // Each page stops at its linked event. Only the final book entry knows
    // about departure; the folded correspondence is from the earlier crisis.
    const std::string chronicle = site.name + ", " + date(crisisYear) + "\n\n" + daily +
        "\n\n" + memory + " " + rememberedExchange + "\n\n" + witnessed +
        "\n\n" + date(end) + "\n\n" + lastEntry +
        " We still " + folk.culture.customDetail + "." + signature;
    addRelic(history, site, finalEvent, 0,
             (site.kind == 4 ? "Shift ledger of " : "Chronicle of ") + site.name,
             chronicle, rng);
    addRelic(history, site, crisisEvent, 1, "A folded account from " + site.name,
             site.name + ", " + date(crisisYear) + "\n\n" +
             (site.id % 3 == 0 ? "Sister,\n\n" : site.id % 3 == 1 ? "To the keeper of our stores,\n\n" : "Neighbors,\n\n") +
             witnessed + " Please keep this with the household papers. I do not want our part in it forgotten." + signature, rng);

    unsigned objectKind = 4;
    std::string objectName, objectText;
    uint32_t objectEvent = exchangeEvent;
    if (site.kind == 2 || (site.abandoned && cause == 0)) {
        objectKind = 2;
        objectEvent = crisisEvent;
        objectName = folk.ruler + "'s Oathkeeper";
        objectText = "A blade marked with the household sign of " + folk.ruler + " of " + polity.name +
                     ". Its guard bears the name " + site.name + ". " + crisis;
    } else if (site.kind == 4) {
        objectKind = 3;
        objectEvent = foundingEvent;
        objectName = founders.worker + "'s First Pick";
        objectText = "The haft carries a tally of shifts and the name " + founders.worker +
                     ". Issued when " + site.name + " opened in " + date(site.founded) +
                     "; the tool was kept as the crew's witness when a new worker took the oath.";
    } else if (site.kind == 1 || site.kind == 6) {
        objectKind = 5;
        objectName = "The " + site.name + " market penny";
        objectText = "A worn market coin struck under " + polity.name + ". " + exchange +
                     " The reverse promises a full measure; a small file mark suggests someone doubted it.";
    } else {
        objectEvent = finalEvent;
        objectName = "The " + folk.worker + " household bowl";
        objectText = "A mended bowl inscribed with " + folk.worker + "'s name. At " + site.name +
                     " it was used by families who kept " + folk.culture.custom + ": they would " +
                     folk.culture.customDetail + ". " + exchange;
    }
    addRelic(history, site, objectEvent, objectKind, objectName, objectText, rng);
}
} // namespace

unsigned defaultHistorySiteCount(uint16_t width, uint16_t height,
                                 const std::function<Corner(int, int)> &sample,
                                 int maxRelief) {
    if (!sample) throw std::invalid_argument("History density requires a terrain sampler");
    if (!width || !height || std::max(width, height) <= 4000)
        return defaultHistorySiteCount(width, height);

    // A 64 m footprint approximates the smaller settlements without scanning
    // billions of world tiles. Probe its center and enclosing corners: ocean,
    // springs and steep ground must not inflate the automatic settlement count.
    const int columns = std::min(128, int(width)), rows = std::min(128, int(height));
    const int relief = std::max(0, maxRelief);
    unsigned usable = 0;
    for (int row = 0; row < rows; ++row) for (int column = 0; column < columns; ++column) {
        const int x = int(uint64_t(2 * column + 1) * width / (2 * columns));
        const int y = int(uint64_t(2 * row + 1) * height / (2 * rows));
        const int x0 = std::max(0, x - 8), x1 = std::min(int(width), x + 8);
        const int y0 = std::max(0, y - 8), y1 = std::min(int(height), y + 8);
        const std::pair<int, int> points[]{{x, y}, {x0, y0}, {x1, y0}, {x0, y1}, {x1, y1}};
        int32_t low = std::numeric_limits<int32_t>::max(), high = std::numeric_limits<int32_t>::min();
        bool suitable = true;
        for (const auto [px, py] : points) {
            const Corner corner = sample(px, py);
            low = std::min(low, corner.height);
            high = std::max(high, corner.height);
            if (corner.height <= 10 || corner.material == 15 || int64_t(high) - low > relief) {
                suitable = false;
                break;
            }
        }
        usable += suitable;
    }
    constexpr uint64_t referenceArea = 32000ull * 32000ull;
    const uint64_t denominator = referenceArea * unsigned(columns * rows);
    const uint64_t count = (uint64_t(width) * height * 8192 * usable + denominator / 2) / denominator;
    return count < 1 ? 1 : count > kMaxHistorySites ? kMaxHistorySites : unsigned(count);
}

WorldHistory generateHistory(uint16_t width, uint16_t height, float spawnX, float spawnY,
                             const HistoryParams &params,
                             const std::function<Corner(int, int)> &sample) {
    if (!sample) throw std::invalid_argument("History generation requires a terrain sampler");
    if (!std::isfinite(spawnX) || !std::isfinite(spawnY))
        throw std::invalid_argument("History generation requires a finite spawn position");
    WorldHistory history;
    history.seed = params.seed;
    Random rng(params.seed);
    constexpr std::array<const char *, 5> ageNames{{
        "the Age of First Hearths", "the Age of Bound Roads", "the Age of Crowns",
        "the Age of Broken Banners", "the Age of Returning Fields"
    }};
    constexpr std::array<unsigned, 6> ageBounds{{0, 320, 720, 1160, 1620, 2001}};
    for (unsigned i = 0; i < ageNames.size(); ++i)
        history.ages.push_back({uint16_t(i + 1), uint16_t(ageBounds[i]),
                                uint16_t(ageBounds[i + 1] - 1), ageNames[i]});

    std::array<unsigned, 8> cultureOrder{};
    std::iota(cultureOrder.begin(), cultureOrder.end(), 0);
    for (unsigned i = 7; i; --i) std::swap(cultureOrder[i], cultureOrder[rng.between(0, i)]);
    constexpr std::array<unsigned, 8> foundingYears{{1, 180, 440, 690, 950, 1210, 1480, 1690}};
    constexpr std::array<unsigned, 8> fallingYears{{570, 810, 1080, 1320, 1540, 1810, 0, 0}};
    constexpr std::array<const char *, 8> polityForms{{
        "Hearths of ", "Covenant of ", "March of ", "Crown of ",
        "Dominion of ", "League of ", "Freeholds of ", "Charter of "
    }};
    std::vector<People> people;
    for (unsigned i = 0; i < foundingYears.size(); ++i) {
        const auto &culture = cultures[cultureOrder[i]];
        const std::string country = std::string(roots[(i * 3 + rng.between(0, 2)) % roots.size()]) +
                                    endings[rng.between(0, endings.size() - 1)];
        const auto founded = uint16_t(foundingYears[i] + (i ? rng.between(0, 25) : 0));
        const auto fallen = uint16_t(fallingYears[i] ? fallingYears[i] + rng.between(0, 40) : 0);
        history.polities.push_back({uint16_t(i + 1), founded, fallen,
                                    polityForms[i] + country, culture.name, culture.customDetail});
        people.push_back({culture, person(rng), person(rng)});
    }

    const unsigned desired = params.siteCount ? std::min(params.siteCount, kMaxHistorySites)
        : defaultHistorySiteCount(width, height, sample, params.maxRelief);
    const int relief = std::max(0, params.maxRelief);
    constexpr std::array<const char *, 16> modifiers{{
        "", "Upper ", "Lower ", "Old ", "High ", "Low ", "East ", "West ",
        "North ", "South ", "Far ", "Little ", "Great ", "Middle ", "White ", "Red "
    }};
    const unsigned nameOffset = rng.between(0, unsigned(roots.size() * endings.size() * modifiers.size() - 1));
    // Each complete hundred has a predictable settlement mix, with the first
    // city and town established early enough to anchor rural clusters.
    constexpr unsigned weights[] = {28, 7, 3, 4, 12, 40, 1, 5};
    std::vector<unsigned> kinds{6, 1, 0, 5, 4, 7, 3, 2};
    for (unsigned kind = 0; kind < 8; ++kind)
        for (unsigned count = 1; count < weights[kind]; ++count) kinds.push_back(kind);
    for (unsigned i = unsigned(kinds.size()) - 1; i > 8; --i)
        std::swap(kinds[i], kinds[rng.between(8, i)]);
    // Automatic large worlds leave room between individual ruins as well as
    // reducing their total count. Explicit counts and smaller maps retain the
    // established close-placement rules.
    SiteIndex index(!params.siteCount && std::max(width, height) > 4000 ? 64 : 4);
    std::vector<size_t> centers;
    history.sites.reserve(desired);
    history.events.reserve(size_t(desired) * 4);
    history.relics.reserve(size_t(desired) * 3);
    for (unsigned i = 0; i < desired; ++i) {
        HistorySite site;
        site.id = uint32_t(history.sites.size() + 1);
        site.kind = uint8_t(kinds[i % kinds.size()]);
        constexpr unsigned minWidth[] = {10, 20, 16, 14, 8, 10, 48, 6};
        constexpr unsigned minHeight[] = {10, 20, 16, 14, 8, 10, 48, 6};
        constexpr unsigned extra[] = {8, 16, 10, 10, 6, 6, 16, 4};
        site.w = uint16_t(minWidth[site.kind] + rng.between(0, extra[site.kind]));
        site.h = uint16_t(minHeight[site.kind] + rng.between(0, extra[site.kind]));
        ClusterCenter cluster{};
        const bool rural = site.kind == 0 || site.kind == 4 || site.kind == 5 || site.kind == 7;
        const bool clustered = rural && !centers.empty() && rng.between(0, 9) < 7;
        if (clustered) {
            const auto &center = history.sites[centers[rng.between(0, unsigned(centers.size() - 1))]];
            cluster = {center.x + center.w / 2, center.y + center.h / 2};
        }
        bool fitted = place(site, width, height, spawnX, spawnY, relief, 256, rng, history.sites,
                            index, clustered ? &cluster : nullptr, sample);
        if (!fitted) {
            // Native small maps have the same mountains packed into fewer tiles.
            // Fit smaller courtyards to their level ground instead of increasing
            // the permitted earthworks or silently generating no history.
            constexpr unsigned minimum[] = {6, 16, 8, 10, 6, 6, 32, 6};
            site.w = uint16_t(std::max(minimum[site.kind], unsigned(site.w) * 3 / 4));
            site.h = uint16_t(std::max(minimum[site.kind], unsigned(site.h) * 3 / 4));
            fitted = place(site, width, height, spawnX, spawnY, relief, 512, rng, history.sites,
                           index, clustered ? &cluster : nullptr, sample);
            if (!fitted) {
                site.w = site.h = uint16_t(minimum[site.kind]);
                fitted = place(site, width, height, spawnX, spawnY, relief, 1280, rng, history.sites,
                               index, clustered ? &cluster : nullptr, sample);
            }
        }
        if (!fitted) continue;

        const unsigned age = unsigned(history.sites.size()) % 5;
        site.founded = uint16_t(age == 0 && history.sites.empty() ? 12 :
                               rng.between(std::max(12u, ageBounds[age]), ageBounds[age + 1] - 90));
        std::vector<uint16_t> rulers;
        for (const auto &polity : history.polities)
            if (polity.founded <= site.founded && (!polity.fallen || polity.fallen > site.founded + 25))
                rulers.push_back(polity.id);
        site.polity = rulers[rng.between(0, unsigned(rulers.size() - 1))];
        const auto &polity = history.polities[site.polity - 1];
        const unsigned latest = polity.fallen ? polity.fallen : history.present;
        const unsigned lifetime = std::min(rng.between(45, 280), latest - site.founded);
        site.abandoned = uint16_t(site.founded + lifetime);
        if (!polity.fallen && site.abandoned >= 1900 && rng.between(0, 2) == 0) site.abandoned = 0;

        // Coprime stepping visits 9,216 distinct names before repeating.
        const unsigned compound = (nameOffset + i * 137u) % (roots.size() * endings.size() * modifiers.size());
        const unsigned placeName = compound % (roots.size() * endings.size());
        site.name = std::string(modifiers[compound / (roots.size() * endings.size())]) +
                    roots[placeName / endings.size()] + endings[placeName % endings.size()] +
                    " " + siteWord(site.kind);
        index.insert(site, history.sites.size());
        if (site.kind == 1 || site.kind == 2 || site.kind == 6) centers.push_back(history.sites.size());
        history.sites.push_back(site);
    }
    if (desired && history.sites.empty())
        throw std::runtime_error("No suitable dry ground for historical sites. Generate a larger or gentler world, or reduce mountain and hill height.");
    // Spatial placement and the chronology are finished before documents are written,
    // so later settlements can remember a real, earlier place elsewhere in the map.
    for (auto &site : history.sites) tellSite(history, site, people, rng);
    std::stable_sort(history.events.begin(), history.events.end(), [](const HistoryEvent &a, const HistoryEvent &b) {
        return a.year < b.year;
    });
    return history;
}
