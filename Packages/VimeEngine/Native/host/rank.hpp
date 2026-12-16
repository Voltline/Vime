#pragma once
#include <vime/host.h>
#include <vime/vime.h>
#include <span>
#include <string>
#include <vector>

namespace vime {
// Only this owned value may leave the serial host executor.
struct RankInput {
    uint64_t revision = 0;
    uint32_t language = 0;
    std::string reading;
    std::vector<std::string> candidates;
    // Bits refer to decoder slots, never the displayed list with overlays.
    uint32_t mixed_corrections = 0;
};
vime_status rank_input(vime_host *host, uint64_t expected, uint32_t budget_us, RankInput &out);
const char *apply_rank(vime_host *host, uint64_t revision, std::span<const int32_t> costs);
}
