// Generated from the supplied 56.36.1 native table constants.
// Shapes come from native_table_shape.json (normal profile); pocket profiles
// come from narrow_properties_raw.json written by the native initializer.
// Do not edit by hand: these are inputs for the experimental bridge only.
#ifndef EIGHTBALL_NATIVE_FORECAST_TABLE_DATA_H
#define EIGHTBALL_NATIVE_FORECAST_TABLE_DATA_H
namespace eightball_native { namespace table_data {
static const double corner[7][2] = {
    {0.0, -10.0},
    {-9.9, 0.6},
    {-11.2, 5.7},
    {-9.7, 9.7},
    {-5.7, 11.2},
    {-0.6, 9.9},
    {10.0, 0.0},
};
static const double tight_corner[7][2] = {
    {0.0, -7.0},
    {-9.9, 0.6},
    {-11.2, 5.7},
    {-9.7, 9.7},
    {-5.7, 11.2},
    {-0.6, 9.9},
    {7.0, 0.0},
};
static const double side[9][2] = {
    {-7.8, 0.0},
    {-6.1, 5.1},
    {-5.7, 9.2},
    {-3.7, 11.9},
    {0.0, 13.2},
    {3.7, 11.9},
    {5.7, 9.2},
    {6.1, 5.1},
    {7.8, 0.0},
};
static const double tight_side[9][2] = {
    {-5.8, 0.0},
    {-6.1, 5.1},
    {-5.7, 9.2},
    {-3.7, 11.9},
    {0.0, 13.2},
    {3.7, 11.9},
    {5.7, 9.2},
    {6.1, 5.1},
    {5.8, 0.0},
};
static const double pockets[6][2] = {
    {-130.8, -67.3},
    {0.0, -72.0},
    {130.8, -67.3},
    {130.8, 67.3},
    {0.0, 72.0},
    {-130.8, 67.3},
};
static const double pocketAimPoints[6][2] = {
    {-125.14314575050763, -61.643145750507614},
    {0.0, -64.0},
    {125.14314575050763, -61.643145750507614},
    {125.14314575050763, 61.643145750507614},
    {0.0, 64.0},
    {-125.14314575050763, 61.643145750507614},
};
static const double tableShape[46][2] = {
    {-127.0, 53.5},
    {-136.9, 64.1},
    {-138.2, 69.2},
    {-136.7, 73.2},
    {-132.7, 74.7},
    {-127.6, 73.4},
    {-117.0, 63.5},
    {-7.8, 63.5},
    {-6.1, 68.6},
    {-5.7, 72.7},
    {-3.7, 75.4},
    {0.0, 76.7},
    {3.7, 75.4},
    {5.7, 72.7},
    {6.1, 68.6},
    {7.8, 63.5},
    {117.0, 63.5},
    {127.6, 73.4},
    {132.7, 74.7},
    {136.7, 73.2},
    {138.2, 69.2},
    {136.9, 64.1},
    {127.0, 53.5},
    {127.0, -53.5},
    {136.9, -64.1},
    {138.2, -69.2},
    {136.7, -73.2},
    {132.7, -74.7},
    {127.6, -73.4},
    {117.0, -63.5},
    {7.8, -63.5},
    {6.1, -68.6},
    {5.7, -72.7},
    {3.7, -75.4},
    {0.0, -76.7},
    {-3.7, -75.4},
    {-5.7, -72.7},
    {-6.1, -68.6},
    {-7.8, -63.5},
    {-117.0, -63.5},
    {-127.6, -73.4},
    {-132.7, -74.7},
    {-136.7, -73.2},
    {-138.2, -69.2},
    {-136.9, -64.1},
    {-127.0, -53.5},
};
static const double kFriction[7] = {0.2, 0.0111, 0.025, 0.0014577259475218659, 196.0, 10.878, 9.8};
static const double kBallRadius = 3.800475;
static const double kBallDensity = 1.667;
static const double kPocketRadius = 8.0;
static const double kTableBounds[4] = {-127.0, -63.5, 254.0, 127.0};
}}  // namespace eightball_native::table_data
#endif
