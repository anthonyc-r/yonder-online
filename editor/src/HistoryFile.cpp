#include "History.hpp"
#include "Height.hpp"

#include <cstring>
#include <stdexcept>
#include <unordered_map>
#include <unordered_set>

namespace {
constexpr size_t kMaxNameBytes = 128;
constexpr size_t kMaxTextBytes = 8192;

void require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

// Reject malformed UTF-8 instead of letting editor/server decoders disagree.
size_t characters(const std::string &text) {
    size_t count = 0;
    for (size_t at = 0; at < text.size(); ++count) {
        const auto first = uint8_t(text[at++]);
        uint32_t value = first;
        unsigned extra = 0;
        if (first >= 0xc2 && first <= 0xdf) { value &= 0x1f; extra = 1; }
        else if (first >= 0xe0 && first <= 0xef) { value &= 0x0f; extra = 2; }
        else if (first >= 0xf0 && first <= 0xf4) { value &= 0x07; extra = 3; }
        else require(first < 0x80, "invalid history UTF-8");
        require(extra <= text.size() - at, "invalid history UTF-8");
        for (unsigned i = 0; i < extra; ++i) {
            const auto next = uint8_t(text[at++]);
            require((next & 0xc0) == 0x80, "invalid history UTF-8");
            value = (value << 6) | (next & 0x3f);
        }
        require((extra != 1 || value >= 0x80) && (extra != 2 || value >= 0x800) &&
                (extra != 3 || value >= 0x10000) && value <= 0x10ffff &&
                !(value >= 0xd800 && value <= 0xdfff) && (value >= 32 || value == 9 || value == 10),
                "invalid history UTF-8");
    }
    return count;
}

void name(const std::string &value) {
    require(!value.empty() && value.size() <= kMaxNameBytes, "bad history name length");
    characters(value);
}
void prose(const std::string &value) {
    require(!value.empty() && value.size() <= kMaxTextBytes, "bad history text length");
    require(characters(value) <= 2000, "history text exceeds 2000 characters");
}
void lifetime(uint16_t founded, uint16_t ended, uint16_t present) {
    require(founded <= present && (!ended || (ended >= founded && ended <= present)),
            "bad history chronology");
}

void validate(const WorldHistory &history, uint16_t width, uint16_t height) {
    require(width && height && history.present == 2000, "bad history world or present year");
    require(!history.ages.empty() && history.ages.size() <= 16 &&
            !history.polities.empty() && history.polities.size() <= 64 &&
            history.events.size() <= kMaxHistoryEvents && history.sites.size() <= kMaxHistorySites &&
            history.relics.size() <= kMaxHistoryRelics, "history record count exceeds limit");
    std::unordered_set<uint16_t> ages;
    std::unordered_map<uint16_t, const HistoryPolity *> polities;
    std::unordered_set<uint32_t> events, relics;
    std::unordered_map<uint32_t, const HistorySite *> sites;
    // A site is at most 64 tiles across. Index its occupied 32-tile cells so
    // thousands of widely scattered sites do not require all-pairs checks.
    std::unordered_map<uint32_t, std::vector<const HistorySite *>> occupied;
    uint32_t nextAgeStart = 0;
    for (const auto &age : history.ages) {
        require(age.id && ages.insert(age.id).second, "duplicate or zero history age ID");
        require(age.start <= age.end && age.end <= history.present &&
                age.start == nextAgeStart, "bad history age chronology");
        nextAgeStart = uint32_t(age.end) + 1;
        name(age.name);
    }
    require(nextAgeStart == uint32_t(history.present) + 1, "history ages do not reach the present");
    for (const auto &polity : history.polities) {
        require(polity.id && polities.emplace(polity.id, &polity).second, "duplicate or zero history polity ID");
        lifetime(polity.founded, polity.fallen, history.present);
        name(polity.name); name(polity.culture); prose(polity.tradition);
    }
    for (const auto &site : history.sites) {
        require(site.id && sites.emplace(site.id, &site).second, "duplicate or zero history site ID");
        require(polities.count(site.polity), "unknown history site polity");
        lifetime(site.founded, site.abandoned, history.present);
        const auto &polity = *polities.at(site.polity);
        require(site.founded >= polity.founded && (!polity.fallen || site.founded <= polity.fallen),
                "history site predates or outlives its founding polity");
        require(site.kind <= 7 && site.condition >= 1 && site.condition <= 100, "bad history site kind or condition");
        require(site.w && site.h && site.w <= 64 && site.h <= 64 && uint32_t(site.x) + site.w <= width &&
                uint32_t(site.y) + site.h <= height, "history site is outside world bounds");
        require(site.elevation >= 0 && site.elevation <= kMaxH, "bad history site elevation");
        for (uint32_t y = site.y / 32; y <= (uint32_t(site.y) + site.h - 1) / 32; ++y)
            for (uint32_t x = site.x / 32; x <= (uint32_t(site.x) + site.w - 1) / 32; ++x) {
                auto &cell = occupied[(y << 16) | x];
                for (const auto *other : cell)
                    require(uint32_t(site.x) + site.w <= other->x || uint32_t(other->x) + other->w <= site.x ||
                            uint32_t(site.y) + site.h <= other->y || uint32_t(other->y) + other->h <= site.y,
                            "overlapping history sites");
                cell.push_back(&site);
            }
        name(site.name);
    }
    for (const auto &event : history.events) {
        require(event.id && events.insert(event.id).second, "duplicate or zero history event ID");
        require(event.year <= history.present && event.kind <= 6, "bad history event year or kind");
        require(polities.count(event.polity) && (!event.other || polities.count(event.other)) &&
                (!event.site || sites.count(event.site)), "unknown history event reference");
        const auto &polity = *polities.at(event.polity);
        require(event.year >= polity.founded && (!polity.fallen || event.year <= polity.fallen) &&
                (!event.site || event.year >= sites.at(event.site)->founded), "bad history event chronology");
        prose(event.text);
    }
    for (const auto &relic : history.relics) {
        require(relic.id && relics.insert(relic.id).second, "duplicate or zero history relic ID");
        const auto site = sites.find(relic.site);
        require(site != sites.end() && events.count(relic.event), "unknown history relic reference");
        require(relic.kind <= 5 && relic.damage <= 99, "bad history relic kind or damage");
        const auto &footprint = *site->second;
        require(relic.x >= footprint.x && uint32_t(relic.x) < uint32_t(footprint.x) + footprint.w &&
                relic.y >= footprint.y && uint32_t(relic.y) < uint32_t(footprint.y) + footprint.h,
                "history relic is outside its site");
        name(relic.name); prose(relic.text);
    }
}

void put16(std::vector<uint8_t> &bytes, uint16_t value) {
    bytes.push_back(uint8_t(value)); bytes.push_back(uint8_t(value >> 8));
}
void put32(std::vector<uint8_t> &bytes, uint32_t value) {
    for (unsigned i = 0; i < 4; ++i) bytes.push_back(uint8_t(value >> (8 * i)));
}
void putText(std::vector<uint8_t> &bytes, const std::string &value) {
    require(bytes.size() + 2 + value.size() <= kMaxHistoryBytes, "history section exceeds 64 MiB");
    put16(bytes, uint16_t(value.size())); bytes.insert(bytes.end(), value.begin(), value.end());
}

struct Reader {
    const std::vector<uint8_t> &bytes;
    size_t at = 0;
    void need(size_t count) const { require(count <= bytes.size() - at, "truncated history section"); }
    uint8_t u8() { need(1); return bytes[at++]; }
    uint16_t u16() { need(2); const uint16_t value = uint16_t(bytes[at]) | uint16_t(bytes[at + 1]) << 8; at += 2; return value; }
    uint32_t u32() {
        need(4); uint32_t value = 0;
        for (unsigned i = 0; i < 4; ++i) value |= uint32_t(bytes[at++]) << (8 * i);
        return value;
    }
    std::string text(size_t limit) {
        const auto count = u16();
        require(count <= limit, "bad history string length"); need(count);
        std::string value(reinterpret_cast<const char *>(bytes.data() + at), count); at += count; return value;
    }
    uint32_t count(bool shortCount, uint32_t limit) {
        const auto value = shortCount ? u16() : u32();
        require(value <= limit, "history record count exceeds limit"); return value;
    }
};
} // namespace

std::vector<uint8_t> encodeHistory(const WorldHistory &history, uint16_t width, uint16_t height) {
    validate(history, width, height);
    std::vector<uint8_t> bytes{'Y', 'H', 'I', 'S'};
    put16(bytes, 1); put32(bytes, history.seed); put16(bytes, history.present);
    put16(bytes, uint16_t(history.ages.size()));
    for (const auto &age : history.ages) {
        put16(bytes, age.id); put16(bytes, age.start); put16(bytes, age.end); putText(bytes, age.name);
    }
    put16(bytes, uint16_t(history.polities.size()));
    for (const auto &polity : history.polities) {
        put16(bytes, polity.id); put16(bytes, polity.founded); put16(bytes, polity.fallen);
        putText(bytes, polity.name); putText(bytes, polity.culture); putText(bytes, polity.tradition);
    }
    put32(bytes, uint32_t(history.events.size()));
    for (const auto &event : history.events) {
        put32(bytes, event.id); put16(bytes, event.year); put16(bytes, event.polity); put16(bytes, event.other);
        bytes.push_back(event.kind); put32(bytes, event.site); putText(bytes, event.text);
    }
    put32(bytes, uint32_t(history.sites.size()));
    for (const auto &site : history.sites) {
        put32(bytes, site.id); put16(bytes, site.polity); put16(bytes, site.founded); put16(bytes, site.abandoned);
        bytes.push_back(site.kind); bytes.push_back(site.condition);
        put16(bytes, site.x); put16(bytes, site.y); put16(bytes, site.w); put16(bytes, site.h);
        put32(bytes, uint32_t(site.elevation)); putText(bytes, site.name);
    }
    put32(bytes, uint32_t(history.relics.size()));
    for (const auto &relic : history.relics) {
        put32(bytes, relic.id); put32(bytes, relic.site); put32(bytes, relic.event); bytes.push_back(relic.kind);
        put16(bytes, relic.x); put16(bytes, relic.y); bytes.push_back(relic.damage);
        putText(bytes, relic.name); putText(bytes, relic.text);
    }
    require(bytes.size() <= kMaxHistoryBytes, "history section exceeds 64 MiB");
    return bytes;
}

WorldHistory decodeHistory(const std::vector<uint8_t> &bytes, uint16_t width, uint16_t height) {
    require(bytes.size() >= 12 && bytes.size() <= kMaxHistoryBytes, "bad history section size");
    require(std::memcmp(bytes.data(), "YHIS", 4) == 0, "bad history magic");
    Reader reader{bytes, 4};
    require(reader.u16() == 1, "unsupported history schema");
    WorldHistory history; history.seed = reader.u32(); history.present = reader.u16();
    history.ages.resize(reader.count(true, 16));
    for (auto &age : history.ages) {
        age.id = reader.u16(); age.start = reader.u16(); age.end = reader.u16(); age.name = reader.text(kMaxNameBytes);
    }
    history.polities.resize(reader.count(true, 64));
    for (auto &polity : history.polities) {
        polity.id = reader.u16(); polity.founded = reader.u16(); polity.fallen = reader.u16();
        polity.name = reader.text(kMaxNameBytes); polity.culture = reader.text(kMaxNameBytes); polity.tradition = reader.text(kMaxTextBytes);
    }
    history.events.resize(reader.count(false, kMaxHistoryEvents));
    for (auto &event : history.events) {
        event.id = reader.u32(); event.year = reader.u16(); event.polity = reader.u16(); event.other = reader.u16();
        event.kind = reader.u8(); event.site = reader.u32(); event.text = reader.text(kMaxTextBytes);
    }
    history.sites.resize(reader.count(false, kMaxHistorySites));
    for (auto &site : history.sites) {
        site.id = reader.u32(); site.polity = reader.u16(); site.founded = reader.u16(); site.abandoned = reader.u16();
        site.kind = reader.u8(); site.condition = reader.u8();
        site.x = reader.u16(); site.y = reader.u16(); site.w = reader.u16(); site.h = reader.u16();
        site.elevation = int32_t(reader.u32()); site.name = reader.text(kMaxNameBytes);
    }
    history.relics.resize(reader.count(false, kMaxHistoryRelics));
    for (auto &relic : history.relics) {
        relic.id = reader.u32(); relic.site = reader.u32(); relic.event = reader.u32(); relic.kind = reader.u8();
        relic.x = reader.u16(); relic.y = reader.u16(); relic.damage = reader.u8();
        relic.name = reader.text(kMaxNameBytes); relic.text = reader.text(kMaxTextBytes);
    }
    require(reader.at == bytes.size(), "trailing history data");
    validate(history, width, height);
    return history;
}
