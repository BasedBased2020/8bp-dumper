// Experimental v8.9.0 live forecast bridge. Only the arm64 Apple build has an
// implementation; every other build returns false and keeps the fitted engine.
#ifndef EIGHTBALL_NATIVE_FORECAST_BRIDGE_H
#define EIGHTBALL_NATIVE_FORECAST_BRIDGE_H

#include "TableAnalysis.h"
#include "TrajectoryPrediction.h"

namespace eightball_native {

// Roll the just-ingested raw snapshot forward through the game's mapped Table
// frame on synthetic Ball objects. The caller's live objects and game memory
// are not changed. Returns true only when a complete forecast was written.
// This is a separate implementation from eightball_r4::PredictTrajectories.
bool PredictLive(const eightball_r4::Analysis &analysis,
                 const eightball_r4::Snapshot &snapshot,
                 eightball_r4::TrajectoryForecast *output);

// Why the most recent Apple-arm64 call returned false. Fixed ASCII string;
// never nil. On non-Apple builds the reason is "unsupported-host".
const char *LastFailure(void);

}  // namespace eightball_native

#endif
