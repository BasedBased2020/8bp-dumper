// Wire layout shared by the injected probe and the host-side trace reader.
// Every sampled number is stored as an IEEE-754 double so the C++ and Python
// layouts have no padding surprises. Addresses and clock values stay uint64_t.
#ifndef EIGHTBALL_PROBE_LAYOUT_H
#define EIGHTBALL_PROBE_LAYOUT_H

#include <stdint.h>

static const char kProbeMagic[8] = {'8', 'B', 'P', 'T', 'R', 'C', '0', '4'};
static const uint32_t kProbeFormatVersion = 1;
static const uint32_t kProbeSampleHz = 60;
static const uint32_t kProbeRingCapacity = 4096;
static const uint32_t kProbeMaxBalls = 16;
static const uint32_t kProbeMaxPotted = 16;
static const uint64_t kProbeMaxFileBytes = 64ULL * 1024ULL * 1024ULL;

struct ProbeFileHeader {
    char magic[8];
    uint32_t version;
    uint32_t headerBytes;
    uint32_t recordBytes;
    uint32_t sampleHz;
    uint64_t sessionId;
    uint64_t wallStartNs;
    uint64_t monoStartNs;
    uint64_t reserved[3];
};

// GameManager: root pointers and scalar gameplay state (56.36.1 offsets).
struct ProbeGame {
    double gameGeneration;                       // 0x568 uint32
    double aimAngleBackup;                      // 0x470 double
    double hideGuidelinesMode;                  // 0x7b0 bool
    double startAim;                            // 0x59c bool
    double visualCueInputWasActive;             // 0x608 bool
    double visualEnglishControlIsActive;        // 0x609 bool
    double ballControlInputWasActive;           // 0x60a bool
    double ballControlInputIsActive;            // 0x60b bool
    double wasAnimatingCueBall;                 // 0x60c bool
    double ballInHandFirstDeactivation;         // 0x60d bool
    double ballInHandStateBackup;               // 0x460 bool
    double playerClassificationBackup;          // 0x464 int32
    double opponentClassificationBackup;        // 0x468 int32
    double ruleStateBackup;                     // 0x46c int32
    double gameMode;                            // 0x624 int32
    double playerWins;                          // 0x654 uint32
    double opponentWins;                        // 0x658 uint32
    double inARowPottedBalls;                   // 0x590 uint32
    double pottedState;                         // 0x594 int32
    double numberOfPottedBalls;                 // 0x598 uint32
    double currentTurnDuration;                 // 0x680 double
    double turnStartServerTimestamp;            // 0x688 int64
    double playerGameServerTimestamp;           // 0x690 int64
    double playerGameRemaining;                 // 0x698 double
    double opponentGameServerTimestamp;         // 0x6a0 int64
    double opponentGameRemaining;               // 0x6a8 double
    double playerTurnTimeFinished;              // 0x6b0 bool
    double currentShotId;                       // 0x6b4 uint32
    double animationDoneSent;                   // 0x6b8 bool
    double changedTurn;                         // 0x6b9 bool
    double aimEventQueueFlushTimeAccum;         // 0x6c0 double
    double playerTurnNumber;                    // 0x740 uint32
    double opponentTurnNumber;                  // 0x744 uint32
    double hasEnteredPlayerTurn;                // 0x81f bool
    double isChallenge;                         // 0x790 bool
};

// VisualCue: input state, angle changes, and power/aim animation.
struct ProbeCue {
    double power;                               // 0x3f0
    double touchesWith0AngleDistance;            // 0x3f8 int32
    double powerMode;                           // 0x3fc bool
    double angleSliderLeftMode;                 // 0x3fd bool
    double angleSliderRightMode;                // 0x3fe bool
    double enabled;                             // 0x3ff bool
    double inputActive;                         // 0x400 bool
    double powerControlActive;                  // 0x401 bool
    double ghostMode;                           // 0x402 bool
    double powerSliderCancelEnabled;            // 0x403 bool
    double inputStart;                          // 0x404 bool
    double aimEnabled;                          // 0x405 bool
    double firstTouchMoveDelayed;               // 0x406 bool
    double firstTouchMove;                      // 0x407 bool
    double filteredFirstInput;                  // 0x408 bool
    double waitingForMode;                      // 0x409 bool
    double waitingModeStartPointX;              // 0x410
    double waitingModeStartPointY;              // 0x418
    double initialTouchPointInPowerBarX;         // 0x420
    double initialTouchPointInPowerBarY;         // 0x428
    double previousTouchPointX;                  // 0x430
    double previousTouchPointY;                  // 0x438
    double powerVectorX;                        // 0x440
    double powerVectorY;                        // 0x448
    double previousAngle;                       // 0x450
    double currentPowerOffset;                  // 0x458
    double powerSliderVisible;                  // 0x460 bool
    double controlMode;                         // 0x4a8 int32
    double maxAngleForPowerMode;                // 0x4b0
    double maxCuePowerOffset;                   // 0x4b8
    double distanceFromTip;                     // 0x4c0
    double minDistanceForDecisionSQ;            // 0x4c8
    double inputActionDelay;                    // 0x4d0
    double angleSpeedMultiplier;                // 0x4d8
    double angleSpeedOnBallMultiplier;          // 0x4e0
    double constantAngleSpeedEnabled;           // 0x4e8 bool
    double constantAngleSpeedFactor;            // 0x4f0
    double startAimAtInputPoint;                // 0x4f8 bool
    double angleSpeedModifierEnabled;           // 0x543 bool
    double angleSpeedModifierUseAimDistanceEnabled; // 0x542 bool
    double numCurrentTouches;                   // 0x568 uint64
    double touchesMovedOnce;                    // 0x570 bool
    double timeStampCounter;                    // 0x588
    double inputInDirectionOfBall;              // 0x590 bool
    double previousDirection;                   // 0x598
    double keepPreviousDirectionOnInverseDirectionOfBall; // 0x5b8 bool
    double directionOfBallVectorX;              // 0x5c0
    double directionOfBallVectorY;              // 0x5c8
    double directionOfBallLeftLimitPointX;       // 0x5d0
    double directionOfBallLeftLimitPointY;       // 0x5d8
    double directionOfBallRightLimitPointX;      // 0x5e0
    double directionOfBallRightLimitPointY;      // 0x5e8
    double directionOfBallRotationPointX;        // 0x5f0
    double directionOfBallRotationPointY;        // 0x5f8
    double drawInputInDirectionOfBall;           // 0x618 bool
    double drawPowerSliderAreas;                // 0x619 bool
    double animateAimAngleTime;                 // 0x630
    double animateAimAngleSpeed;                // 0x638
    double animateAimAngleTarget;               // 0x640
    double animatePowerTime;                    // 0x648
    double animatePowerSpeed;                   // 0x650
    double animatePowerTarget;                  // 0x658
    double userSensitivity;                     // 0x660
    double tapToAimRemainingTime;               // 0x668
    double waitingForTapToAim;                  // 0x670 bool
    double startTouchPointX;                    // 0x678
    double startTouchPointY;                    // 0x680
    double currentAngleMultiplier;              // 0x688
    double hideGuidelinesMode;                  // 0x690 bool
};

// VisualEnglishControl (GameManager + 0x510): spin/English state.
struct ProbeEnglish {
    double enabled;                             // 0x3ec bool
    double inputActive;                         // 0x3ed bool
    double ghostMode;                           // 0x3ee bool
    double inputStart;                          // 0x3ef bool
    double enteredInputArea;                    // 0x3f0 bool
    double englishX;                            // 0x3f8
    double englishY;                            // 0x400
    double inputRadius;                         // 0x408
    double defaultInputRadius;                  // 0x410
    double reducedInputRadius;                  // 0x418
    double cueBallWidth;                        // 0x420
    double cueBallHeight;                       // 0x428
    double numCurrentTouches;                   // 0x458 uint64
    double spinLevel;                           // 0x468 uint32
    double cueCollectionRank;                   // 0x46c uint32
    double animateEnglishTime;                  // 0x470
    double animateEnglishSpeedX;                // 0x478
    double animateEnglishSpeedY;                // 0x480
    double animateEnglishTargetX;               // 0x488
    double animateEnglishTargetY;               // 0x490
};

// VisualCueBallControl (GameManager + 0x518): cue-ball placement state.
struct ProbeBallControl {
    double lastBigBallNumber;                   // 0x3f0 uint32
    double enabled;                             // 0x3f4 bool
    double inputActive;                         // 0x3f5 bool
    double inputStart;                          // 0x3f6 bool
    double ghostMode;                           // 0x3f7 bool
    double numCurrentTouches;                   // 0x410 uint64
    double animateCueBallPositionTime;          // 0x428
    double animateSpeedX;                       // 0x430
    double animateSpeedY;                       // 0x438
    double animateTargetX;                      // 0x440
    double animateTargetY;                      // 0x448
    double currentAnimationX;                   // 0x450
    double currentAnimationY;                   // 0x458
};

// Ball and its BallPhysicsProperties, read directly from Ball+offset.
struct ProbeBall {
    uint64_t address;
    double positionX;                           // 0x20
    double positionY;                           // 0x28
    double velocityX;                           // 0x30
    double velocityY;                           // 0x38
    double radius;                              // 0x40
    double spinX;                               // 0x48
    double spinY;                               // 0x50
    double spinZ;                               // 0x58
    double mass;                                // 0x60
    double volume;                              // 0x68
    double classification;                      // 0xa8 int32
    double state;                               // 0xac int32
    double number;                              // 0xb0 uint32
    double ballSpriteNumber;                    // 0xb4 uint32
    double modified;                            // 0xb8 bool
    double movable;                             // 0xb9 bool
    double hasHighlight;                        // 0xba bool
    double hasShadow;                           // 0xbb bool
    double shouldGoOnRailWhenPocketed;          // 0xbc bool
};

struct ProbeRecord {
    uint64_t monotonicNs;
    uint64_t wallclockNs;
    uint64_t sampleNo;
    uint64_t gmAddress;
    uint64_t tableAddress;
    uint64_t cueAddress;
    uint64_t guideAddress;
    uint64_t cueWideAddress;
    uint64_t englishAddress;
    uint64_t ballControlAddress;
    uint64_t gameHudAddress;
    uint64_t playerAddress;
    uint64_t opponentAddress;
    uint64_t lastPlayerAddress;
    uint64_t controlBallAddress;
    uint64_t ballCount;
    uint64_t sampledBalls;
    uint64_t pottedCount;
    uint64_t pottedBallAddresses[kProbeMaxPotted];
    double guideAimAngle;                       // VisualGuide + 0x28
    double guideSecondDouble;                   // VisualGuide + 0x48
    ProbeGame game;
    ProbeCue cue;
    ProbeEnglish english;
    ProbeBallControl control;
    ProbeBall balls[kProbeMaxBalls];
};

#endif
