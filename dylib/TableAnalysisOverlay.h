// R4 overlay entry points. Main thread only, called beside the v7 experiment.
// The implementation is read-only with respect to game memory.
#ifndef EIGHTBALL_TABLE_ANALYSIS_OVERLAY_H
#define EIGHTBALL_TABLE_ANALYSIS_OVERLAY_H

#import <Foundation/Foundation.h>

@class UIView;
struct ProbeRecord;

typedef void (^EightBallR4ChangeHandler)(void);

void EightBallR4Configure(NSString *directory, NSString *stamp, uint64_t sessionId);
void EightBallR4ProcessRecord(const ProbeRecord &rec);
UIView *EightBallR4CreateView(void);
void EightBallR4SetEnabled(BOOL enabled);
BOOL EightBallR4IsEnabled(void);
// Separate default-off opt-in. Forecasts are computed only while the R4 table
// map is enabled; Master is independent, and no forecast executes a shot.
void EightBallR4SetPredictionEnabled(BOOL enabled);
BOOL EightBallR4IsPredictionEnabled(void);
void EightBallR4SetChangeHandler(EightBallR4ChangeHandler handler);
NSString *EightBallR4StatusLine(void);

#endif
