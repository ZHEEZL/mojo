// Register traits in the statically linked Windows compiler only. The shared
// plugin provides its traits through M_KGEN_getTargetTraits instead.
#include "Target/max_license/NVPTX/NVPTXTraits.h"

namespace M::KGEN {
namespace {
RegisterTargetTraits<NVPTXTraits> registerNVPTXTraits;
} // namespace
} // namespace M::KGEN
