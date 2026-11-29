#pragma once
#include "MapFile.hpp"

// Step two requires clean terrain. Clear an existing history before replacing it.
void generateMapHistory(YMap &map, const HistoryParams &params);
void applyHistoryCorner(Corner &corner, const HistorySite &site, int x, int y);
bool inHistorySite(const HistorySite &site, int x, int y);

void applyMapHistory(YMap &map, const WorldHistory &history);
// Recovery state is retained in memory only; reopening a historical map cannot
// reconstruct terrain and trees that were removed before the file was saved.
bool canClearMapHistory(const YMap &map);
void clearMapHistory(YMap &map);
void saveHistoryAsset(const std::string &path, const WorldHistory &history, uint16_t width, uint16_t height);
WorldHistory loadHistoryAsset(const std::string &path, uint16_t width, uint16_t height);
void writeHistoryChronicle(const std::string &path, const WorldHistory &history);
