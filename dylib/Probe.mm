// Dynamic probe for 8 Ball Pool iOS 56.36.1 (arm64).
//
// Samples the mapped game objects on the main run loop while the game is
// running, buffers fixed-size records in a lock-free SPSC ring, and drains
// them to Documents/8bp_probe as a binary trace. The v4 trace format and all
// observation code are unchanged in v7. AimSolveOverlay.mm computes a direct-pot
// heading from live table geometry and adds the single, opt-in guideAimAngle
// write with its JSONL evidence log. Invalid geometry writes nothing.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>

#include "ProbeLayout.h"
#include "ProbeIdentity.h"

#include <cmath>
#include <algorithm>
#include <atomic>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static_assert(sizeof(ProbeFileHeader) == 72, "trace header layout changed");
static_assert(sizeof(ProbeBall) == 160, "ball layout changed");
static_assert(sizeof(ProbeRecord) == 3944, "trace record layout changed");

// v7 automatic aim, implemented in AimSolveOverlay.mm. The probe calls
// these only on its main-thread sample timer.
void EightBallV7Configure(NSString *directory, NSString *stamp, uint64_t sessionId);
void EightBallV7InstallOverlay(void);
void EightBallV7ProcessRecord(ProbeRecord &rec);
NSString *EightBallV7EventFileName(void);

// ---------------------------------------------------------------------------
// Layout constants, all relative to the owning object. Provenance is in
// 8bp_build/extraction/8bp_offsets_56.36.1.json.
// ---------------------------------------------------------------------------
static const uintptr_t GM_TABLE = 0x430;
static const uintptr_t GM_VISUAL_CUE = 0x500;
static const uintptr_t GM_VISUAL_CUE_WIDE = 0x508;
static const uintptr_t GM_VISUAL_ENGLISH = 0x510;
static const uintptr_t GM_VISUAL_CUE_BALL_CONTROL = 0x518;
static const uintptr_t GM_GAME_HUD = 0x528;
static const uintptr_t GM_PLAYER = 0x558;
static const uintptr_t GM_OPPONENT = 0x560;
static const uintptr_t GM_LAST_PLAYER = 0x738;
static const uintptr_t VC_VISUAL_GUIDE = 0x3e8;
static const uintptr_t CONTROL_BALL = 0x3e8;
static const uintptr_t TABLE_BALLS = 0x498;
static const uintptr_t TABLE_BALLS_POTTED = 0x4a0;

static inline uintptr_t AddrOf(id object) {
    return (uintptr_t)(__bridge void *)object;
}

static inline bool IsPlausibleDataPointer(uintptr_t value) {
    return value >= 0x100000000ULL && value < 0x0001000000000000ULL && (value & 7u) == 0;
}

static inline uintptr_t RPtr(uintptr_t base, uintptr_t offset) {
    return base ? *(volatile const uintptr_t *)(base + offset) : 0;
}

static inline double RD(uintptr_t base, uintptr_t offset) {
    return base ? *(volatile const double *)(base + offset) : 0.0;
}

static inline double RU8(uintptr_t base, uintptr_t offset) {
    return base ? (double)*(volatile const uint8_t *)(base + offset) : 0.0;
}

static inline double RU32(uintptr_t base, uintptr_t offset) {
    return base ? (double)*(volatile const uint32_t *)(base + offset) : 0.0;
}

static inline double RS32(uintptr_t base, uintptr_t offset) {
    return base ? (double)*(volatile const int32_t *)(base + offset) : 0.0;
}

static inline double RS64(uintptr_t base, uintptr_t offset) {
    return base ? (double)*(volatile const int64_t *)(base + offset) : 0.0;
}

static inline double RU64(uintptr_t base, uintptr_t offset) {
    return base ? (double)*(volatile const uint64_t *)(base + offset) : 0.0;
}

static id SharedGameManager(void) {
    Class cls = objc_getClass("GameManager");
    if (!cls) return nil;
    SEL shared = sel_registerName("sharedGameManager");
    if (![cls respondsToSelector:shared]) return nil;
    id (*send)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return send((id)cls, shared);
}

// ---------------------------------------------------------------------------
// Snapshot readers. Every read is bounded by an object already reached from
// GameManager and runs on the main thread alongside the game.
// ---------------------------------------------------------------------------
static void FillGame(ProbeGame &g, uintptr_t b) {
    g.gameGeneration = RU32(b, 0x568);
    g.aimAngleBackup = RD(b, 0x470);
    g.hideGuidelinesMode = RU8(b, 0x7b0);
    g.startAim = RU8(b, 0x59c);
    g.visualCueInputWasActive = RU8(b, 0x608);
    g.visualEnglishControlIsActive = RU8(b, 0x609);
    g.ballControlInputWasActive = RU8(b, 0x60a);
    g.ballControlInputIsActive = RU8(b, 0x60b);
    g.wasAnimatingCueBall = RU8(b, 0x60c);
    g.ballInHandFirstDeactivation = RU8(b, 0x60d);
    g.ballInHandStateBackup = RU8(b, 0x460);
    g.playerClassificationBackup = RS32(b, 0x464);
    g.opponentClassificationBackup = RS32(b, 0x468);
    g.ruleStateBackup = RS32(b, 0x46c);
    g.gameMode = RS32(b, 0x624);
    g.playerWins = RU32(b, 0x654);
    g.opponentWins = RU32(b, 0x658);
    g.inARowPottedBalls = RU32(b, 0x590);
    g.pottedState = RS32(b, 0x594);
    g.numberOfPottedBalls = RU32(b, 0x598);
    g.currentTurnDuration = RD(b, 0x680);
    g.turnStartServerTimestamp = RS64(b, 0x688);
    g.playerGameServerTimestamp = RS64(b, 0x690);
    g.playerGameRemaining = RD(b, 0x698);
    g.opponentGameServerTimestamp = RS64(b, 0x6a0);
    g.opponentGameRemaining = RD(b, 0x6a8);
    g.playerTurnTimeFinished = RU8(b, 0x6b0);
    g.currentShotId = RU32(b, 0x6b4);
    g.animationDoneSent = RU8(b, 0x6b8);
    g.changedTurn = RU8(b, 0x6b9);
    g.aimEventQueueFlushTimeAccum = RD(b, 0x6c0);
    g.playerTurnNumber = RU32(b, 0x740);
    g.opponentTurnNumber = RU32(b, 0x744);
    g.hasEnteredPlayerTurn = RU8(b, 0x81f);
    g.isChallenge = RU8(b, 0x790);
}

static void FillCue(ProbeCue &c, uintptr_t b) {
    c.power = RD(b, 0x3f0);
    c.touchesWith0AngleDistance = RS32(b, 0x3f8);
    c.powerMode = RU8(b, 0x3fc);
    c.angleSliderLeftMode = RU8(b, 0x3fd);
    c.angleSliderRightMode = RU8(b, 0x3fe);
    c.enabled = RU8(b, 0x3ff);
    c.inputActive = RU8(b, 0x400);
    c.powerControlActive = RU8(b, 0x401);
    c.ghostMode = RU8(b, 0x402);
    c.powerSliderCancelEnabled = RU8(b, 0x403);
    c.inputStart = RU8(b, 0x404);
    c.aimEnabled = RU8(b, 0x405);
    c.firstTouchMoveDelayed = RU8(b, 0x406);
    c.firstTouchMove = RU8(b, 0x407);
    c.filteredFirstInput = RU8(b, 0x408);
    c.waitingForMode = RU8(b, 0x409);
    c.waitingModeStartPointX = RD(b, 0x410);
    c.waitingModeStartPointY = RD(b, 0x418);
    c.initialTouchPointInPowerBarX = RD(b, 0x420);
    c.initialTouchPointInPowerBarY = RD(b, 0x428);
    c.previousTouchPointX = RD(b, 0x430);
    c.previousTouchPointY = RD(b, 0x438);
    c.powerVectorX = RD(b, 0x440);
    c.powerVectorY = RD(b, 0x448);
    c.previousAngle = RD(b, 0x450);
    c.currentPowerOffset = RD(b, 0x458);
    c.powerSliderVisible = RU8(b, 0x460);
    c.controlMode = RS32(b, 0x4a8);
    c.maxAngleForPowerMode = RD(b, 0x4b0);
    c.maxCuePowerOffset = RD(b, 0x4b8);
    c.distanceFromTip = RD(b, 0x4c0);
    c.minDistanceForDecisionSQ = RD(b, 0x4c8);
    c.inputActionDelay = RD(b, 0x4d0);
    c.angleSpeedMultiplier = RD(b, 0x4d8);
    c.angleSpeedOnBallMultiplier = RD(b, 0x4e0);
    c.constantAngleSpeedEnabled = RU8(b, 0x4e8);
    c.constantAngleSpeedFactor = RD(b, 0x4f0);
    c.startAimAtInputPoint = RU8(b, 0x4f8);
    c.angleSpeedModifierEnabled = RU8(b, 0x543);
    c.angleSpeedModifierUseAimDistanceEnabled = RU8(b, 0x542);
    c.numCurrentTouches = RU64(b, 0x568);
    c.touchesMovedOnce = RU8(b, 0x570);
    c.timeStampCounter = RD(b, 0x588);
    c.inputInDirectionOfBall = RU8(b, 0x590);
    c.previousDirection = RD(b, 0x598);
    c.keepPreviousDirectionOnInverseDirectionOfBall = RU8(b, 0x5b8);
    c.directionOfBallVectorX = RD(b, 0x5c0);
    c.directionOfBallVectorY = RD(b, 0x5c8);
    c.directionOfBallLeftLimitPointX = RD(b, 0x5d0);
    c.directionOfBallLeftLimitPointY = RD(b, 0x5d8);
    c.directionOfBallRightLimitPointX = RD(b, 0x5e0);
    c.directionOfBallRightLimitPointY = RD(b, 0x5e8);
    c.directionOfBallRotationPointX = RD(b, 0x5f0);
    c.directionOfBallRotationPointY = RD(b, 0x5f8);
    c.drawInputInDirectionOfBall = RU8(b, 0x618);
    c.drawPowerSliderAreas = RU8(b, 0x619);
    c.animateAimAngleTime = RD(b, 0x630);
    c.animateAimAngleSpeed = RD(b, 0x638);
    c.animateAimAngleTarget = RD(b, 0x640);
    c.animatePowerTime = RD(b, 0x648);
    c.animatePowerSpeed = RD(b, 0x650);
    c.animatePowerTarget = RD(b, 0x658);
    c.userSensitivity = RD(b, 0x660);
    c.tapToAimRemainingTime = RD(b, 0x668);
    c.waitingForTapToAim = RU8(b, 0x670);
    c.startTouchPointX = RD(b, 0x678);
    c.startTouchPointY = RD(b, 0x680);
    c.currentAngleMultiplier = RD(b, 0x688);
    c.hideGuidelinesMode = RU8(b, 0x690);
}

static void FillEnglish(ProbeEnglish &e, uintptr_t b) {
    e.enabled = RU8(b, 0x3ec);
    e.inputActive = RU8(b, 0x3ed);
    e.ghostMode = RU8(b, 0x3ee);
    e.inputStart = RU8(b, 0x3ef);
    e.enteredInputArea = RU8(b, 0x3f0);
    e.englishX = RD(b, 0x3f8);
    e.englishY = RD(b, 0x400);
    e.inputRadius = RD(b, 0x408);
    e.defaultInputRadius = RD(b, 0x410);
    e.reducedInputRadius = RD(b, 0x418);
    e.cueBallWidth = RD(b, 0x420);
    e.cueBallHeight = RD(b, 0x428);
    e.numCurrentTouches = RU64(b, 0x458);
    e.spinLevel = RU32(b, 0x468);
    e.cueCollectionRank = RU32(b, 0x46c);
    e.animateEnglishTime = RD(b, 0x470);
    e.animateEnglishSpeedX = RD(b, 0x478);
    e.animateEnglishSpeedY = RD(b, 0x480);
    e.animateEnglishTargetX = RD(b, 0x488);
    e.animateEnglishTargetY = RD(b, 0x490);
}

static void FillBallControl(ProbeBallControl &c, uintptr_t b) {
    c.lastBigBallNumber = RU32(b, 0x3f0);
    c.enabled = RU8(b, 0x3f4);
    c.inputActive = RU8(b, 0x3f5);
    c.inputStart = RU8(b, 0x3f6);
    c.ghostMode = RU8(b, 0x3f7);
    c.numCurrentTouches = RU64(b, 0x410);
    c.animateCueBallPositionTime = RD(b, 0x428);
    c.animateSpeedX = RD(b, 0x430);
    c.animateSpeedY = RD(b, 0x438);
    c.animateTargetX = RD(b, 0x440);
    c.animateTargetY = RD(b, 0x448);
    c.currentAnimationX = RD(b, 0x450);
    c.currentAnimationY = RD(b, 0x458);
}

static void FillOneBall(ProbeBall &o, uintptr_t b) {
    o.address = b;
    o.positionX = RD(b, 0x20);
    o.positionY = RD(b, 0x28);
    o.velocityX = RD(b, 0x30);
    o.velocityY = RD(b, 0x38);
    o.radius = RD(b, 0x40);
    o.spinX = RD(b, 0x48);
    o.spinY = RD(b, 0x50);
    o.spinZ = RD(b, 0x58);
    o.mass = RD(b, 0x60);
    o.volume = RD(b, 0x68);
    o.classification = RS32(b, 0xa8);
    o.state = RS32(b, 0xac);
    o.number = RU32(b, 0xb0);
    o.ballSpriteNumber = RU32(b, 0xb4);
    o.modified = RU8(b, 0xb8);
    o.movable = RU8(b, 0xb9);
    o.hasHighlight = RU8(b, 0xba);
    o.hasShadow = RU8(b, 0xbb);
    o.shouldGoOnRailWhenPocketed = RU8(b, 0xbc);
}

static void FillBalls(ProbeRecord &rec, uintptr_t table) {
    if (!IsPlausibleDataPointer(table)) return;
    uintptr_t arrayPointer = RPtr(table, TABLE_BALLS);
    if (IsPlausibleDataPointer(arrayPointer)) {
        id object = (__bridge id)(void *)arrayPointer;
        if ([object isKindOfClass:[NSArray class]]) {
            NSArray *balls = (NSArray *)object;
            NSUInteger count = balls.count;
            rec.ballCount = count;
            Class ballClass = objc_getClass("Ball");
            NSUInteger limit = std::min<NSUInteger>(count, kProbeMaxBalls);
            for (NSUInteger i = 0; i < limit; i++) {
                @autoreleasepool {
                    id ball = [balls objectAtIndex:i];
                    if (!ball) continue;
                    if (ballClass && ![ball isKindOfClass:ballClass]) continue;
                    uintptr_t address = AddrOf(ball);
                    if (!IsPlausibleDataPointer(address)) continue;
                    FillOneBall(rec.balls[i], address);
                    rec.sampledBalls++;
                }
            }
        }
    }

    uintptr_t pottedPointer = RPtr(table, TABLE_BALLS_POTTED);
    if (!IsPlausibleDataPointer(pottedPointer)) return;
    id pottedObject = (__bridge id)(void *)pottedPointer;
    if (![pottedObject isKindOfClass:[NSArray class]]) return;
    NSArray *potted = (NSArray *)pottedObject;
    NSUInteger pottedCount = potted.count;
    rec.pottedCount = pottedCount;
    NSUInteger pottedLimit = std::min<NSUInteger>(pottedCount, kProbeMaxPotted);
    for (NSUInteger i = 0; i < pottedLimit; i++) {
        @autoreleasepool {
            id item = [potted objectAtIndex:i];
            if (item) rec.pottedBallAddresses[i] = AddrOf(item);
        }
    }
}

// ---------------------------------------------------------------------------
// In-process ring: main-thread producer, one background consumer.
// ---------------------------------------------------------------------------
static ProbeRecord gRing[kProbeRingCapacity];
static std::atomic<uint64_t> gHead{0};
static std::atomic<uint64_t> gTail{0};
static std::atomic<uint64_t> gDropped{0};
static uint64_t gSampleCounter = 0;

static uint64_t NowNs(clockid_t clockId) {
    struct timespec ts;
    if (clock_gettime(clockId, &ts) != 0) return 0;
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static void ProduceSample(void) {
    ProbeRecord rec{};
    rec.monotonicNs = NowNs(CLOCK_MONOTONIC);
    rec.wallclockNs = NowNs(CLOCK_REALTIME);
    rec.sampleNo = ++gSampleCounter;

    @autoreleasepool {
        id gm = SharedGameManager();
        if (gm) {
            uintptr_t gmAddr = AddrOf(gm);
            rec.gmAddress = gmAddr;
            rec.tableAddress = RPtr(gmAddr, GM_TABLE);
            rec.cueAddress = RPtr(gmAddr, GM_VISUAL_CUE);
            rec.cueWideAddress = RPtr(gmAddr, GM_VISUAL_CUE_WIDE);
            rec.englishAddress = RPtr(gmAddr, GM_VISUAL_ENGLISH);
            rec.ballControlAddress = RPtr(gmAddr, GM_VISUAL_CUE_BALL_CONTROL);
            rec.gameHudAddress = RPtr(gmAddr, GM_GAME_HUD);
            rec.playerAddress = RPtr(gmAddr, GM_PLAYER);
            rec.opponentAddress = RPtr(gmAddr, GM_OPPONENT);
            rec.lastPlayerAddress = RPtr(gmAddr, GM_LAST_PLAYER);

            FillGame(rec.game, gmAddr);
            if (IsPlausibleDataPointer(rec.cueAddress)) {
                FillCue(rec.cue, rec.cueAddress);
                rec.guideAddress = RPtr(rec.cueAddress, VC_VISUAL_GUIDE);
                if (IsPlausibleDataPointer(rec.guideAddress)) {
                    rec.guideAimAngle = RD(rec.guideAddress, 0x28);
                    rec.guideSecondDouble = RD(rec.guideAddress, 0x48);
                }
            }
            if (IsPlausibleDataPointer(rec.englishAddress)) {
                FillEnglish(rec.english, rec.englishAddress);
            }
            if (IsPlausibleDataPointer(rec.ballControlAddress)) {
                FillBallControl(rec.control, rec.ballControlAddress);
                rec.controlBallAddress = RPtr(rec.ballControlAddress, CONTROL_BALL);
            }
            FillBalls(rec, rec.tableAddress);
        }
    }

    EightBallV7ProcessRecord(rec);

    uint64_t head = gHead.load(std::memory_order_relaxed);
    if (head - gTail.load(std::memory_order_acquire) >= kProbeRingCapacity) {
        gDropped.fetch_add(1, std::memory_order_relaxed);
        return;
    }
    gRing[head % kProbeRingCapacity] = rec;
    gHead.store(head + 1, std::memory_order_release);
}

// ---------------------------------------------------------------------------
// Disk consumer. Only this serial queue touches the file state below.
// ---------------------------------------------------------------------------
static NSString *gProbeDirectory = nil;
static NSString *gSessionStamp = nil;
static dispatch_queue_t gWriterQueue = nil;
static dispatch_source_t gWriterTimer = nil;
static uint64_t gSessionId = 0;
static uint64_t gWallStartNs = 0;
static uint64_t gMonoStartNs = 0;
static uint32_t gNextPart = 1;
static int gFd = -1;
static uint64_t gPartBytes = 0;
static uint64_t gRecordsWritten = 0;
static uint32_t gFileErrors = 0;

static bool WriteAll(int fd, const void *bytes, size_t length) {
    const uint8_t *p = (const uint8_t *)bytes;
    size_t done = 0;
    while (done < length) {
        ssize_t n = write(fd, p + done, length - done);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        done += (size_t)n;
    }
    return true;
}

static void CloseCurrentFile(void) {
    if (gFd >= 0) {
        close(gFd);
        gFd = -1;
    }
    gPartBytes = 0;
}

static bool OpenNextTraceFile(void) {
    if (!gProbeDirectory || !gSessionStamp) return false;
    NSString *name = [NSString stringWithFormat:@"8bp_trace_%@_%08x_%03u.bin",
                      gSessionStamp, (unsigned)(gSessionId & 0xffffffffULL), gNextPart++];
    NSString *path = [gProbeDirectory stringByAppendingPathComponent:name];
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        NSLog(@"[8bp-probe] open failed %@: %s", path, strerror(errno));
        return false;
    }
    ProbeFileHeader header{};
    memcpy(header.magic, kProbeMagic, sizeof(header.magic));
    header.version = kProbeFormatVersion;
    header.headerBytes = sizeof(ProbeFileHeader);
    header.recordBytes = sizeof(ProbeRecord);
    header.sampleHz = kProbeSampleHz;
    header.sessionId = gSessionId;
    header.wallStartNs = gWallStartNs;
    header.monoStartNs = gMonoStartNs;
    if (!WriteAll(fd, &header, sizeof(header))) {
        NSLog(@"[8bp-probe] header write failed %@: %s", path, strerror(errno));
        close(fd);
        unlink(path.fileSystemRepresentation);
        return false;
    }
    gFd = fd;
    gPartBytes = sizeof(header);
    NSLog(@"[8bp-probe] trace %@ (%zu-byte records, %u Hz)",
          path, sizeof(ProbeRecord), kProbeSampleHz);
    return true;
}

static void DrainRing(void) {
    uint64_t tail = gTail.load(std::memory_order_relaxed);
    uint64_t head = gHead.load(std::memory_order_acquire);
    while (tail < head) {
        if (gFd < 0 && !OpenNextTraceFile()) {
            uint64_t lost = head - tail;
            gDropped.fetch_add(lost, std::memory_order_relaxed);
            tail = head;
            break;
        }
        if (gPartBytes + sizeof(ProbeRecord) > kProbeMaxFileBytes) {
            CloseCurrentFile();
            if (!OpenNextTraceFile()) {
                uint64_t lost = head - tail;
                gDropped.fetch_add(lost, std::memory_order_relaxed);
                tail = head;
                break;
            }
        }
        uint64_t offsetInRing = tail % kProbeRingCapacity;
        uint64_t contiguous = kProbeRingCapacity - offsetInRing;
        uint64_t availableRecords = head - tail;
        uint64_t roomRecords = (kProbeMaxFileBytes - gPartBytes) / sizeof(ProbeRecord);
        uint64_t count = std::min(std::min(contiguous, availableRecords), roomRecords);
        if (count == 0) continue;
        size_t bytes = (size_t)count * sizeof(ProbeRecord);
        if (!WriteAll(gFd, &gRing[offsetInRing], bytes)) {
            NSLog(@"[8bp-probe] write failed after %llu records: %s",
                  (unsigned long long)gRecordsWritten, strerror(errno));
            gFileErrors++;
            CloseCurrentFile();
            break;
        }
        gPartBytes += bytes;
        gRecordsWritten += count;
        tail += count;
    }
    gTail.store(tail, std::memory_order_release);
}

static void FlushAndSync(void) {
    DrainRing();
    if (gFd >= 0) fsync(gFd);
}

static dispatch_source_t MakeTimer(dispatch_queue_t queue, uint64_t intervalNs,
                                   uint64_t leewayNs, dispatch_block_t body) {
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)intervalNs),
                              intervalNs, leewayNs);
    dispatch_source_set_event_handler(timer, body);
    dispatch_resume(timer);
    return timer;
}

static NSString *CreateProbeDirectory(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *documents = [[fm URLsForDirectory:NSDocumentDirectory
                                   inDomains:NSUserDomainMask] firstObject];
    NSString *dir = [documents.path stringByAppendingPathComponent:@"8bp_probe"];
    NSError *error = nil;
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
        NSLog(@"[8bp-probe] Documents directory failed: %@", error);
        dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"8bp_probe"];
        error = nil;
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error]) {
            NSLog(@"[8bp-probe] fallback directory failed: %@", error);
            return nil;
        }
    }
    return dir;
}

static void WriteSessionInfo(void) {
    if (!gProbeDirectory) return;
    NSISO8601DateFormatter *formatter = [[NSISO8601DateFormatter alloc] init];
    NSString *started = [formatter stringFromDate:[NSDate date]];
    NSDictionary *info = @{
        @"product": @EIGHTBALL_PROBE_PRODUCT,
        @"probeVersion": @EIGHTBALL_PROBE_VERSION,
        @"eventSchema": @EIGHTBALL_EVENT_SCHEMA,
        @"formatVersion": @(kProbeFormatVersion),
        @"headerBytes": @(sizeof(ProbeFileHeader)),
        @"recordBytes": @(sizeof(ProbeRecord)),
        @"nominalSampleHz": @(kProbeSampleHz),
        @"sessionIdHex": [NSString stringWithFormat:@"%016llx", (unsigned long long)gSessionId],
        @"startedUTC": started ?: @"",
        @"tracePrefix": [@"8bp_trace_" stringByAppendingString:gSessionStamp ?: @""],
        @"eventLog": EightBallV7EventFileName(),
        @"controlMode": @"automatic_direct_pot_aim_guarded_r2_power_guarded_r3_spin_and_opt_in_read_only_r4_on_table_trajectories_and_experimental_trajectory_forecast",
        @"writeTarget": @"VisualGuide.guideAimAngle (guideAddress+0x28) for v7 aim; VisualCue.mPower (cueAddress+0x3f0) through the original setPower method for R2; R3 interposes the original VisualEnglishControl updateEnglish:/setEnglish: arguments for the trial control and makes no direct memory stores. Aim, power and spin cannot be armed together.",
        @"powerGuard": @"After one guarded target store, original -[VisualCue setPower:] calls for the exact trial cue are redirected to the selected target until launch or timeout.",
        @"spinGuard": @"R3 lazily interposes the original VisualEnglishControl updateEnglish:/setEnglish: methods for the exact trial control and redirects their value argument to the selected in-disk vector until launch, cancel, master-off or inactivity timeout.",
        @"tableAnalysis": @"R4 is opt-in, default-off and read-only. Observed trails and the separate experimental forecast path toggle draw directly on the game table from on-device 56.36.1 visual-node offsets. Cue, solids and eight use connected identity-coloured lines; stripes use dashed identity-coloured lines. No explicit game-memory stores, shot execution or calibrated probabilities. Independent of Master Enable.",
        @"defaultAllWritesDisabled": @YES,
        @"send": @"Send the .bin trace files, session.json, and the matching 8bp_v8_events_*.jsonl.",
    };
    NSError *error = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:info options:NSJSONWritingPrettyPrinted error:&error];
    if (!json) {
        NSLog(@"[8bp-probe] session info encode failed: %@", error);
        return;
    }
    NSString *path = [gProbeDirectory stringByAppendingPathComponent:@"session.json"];
    if (![json writeToFile:path options:NSDataWritingAtomic error:&error]) {
        NSLog(@"[8bp-probe] session info write failed: %@", error);
    }
}

@interface EightBallDynamicProbe : NSObject
@property (nonatomic, strong) NSTimer *sampleTimer;
- (void)start;
@end

@implementation EightBallDynamicProbe

- (void)start {
    gSessionId = ((uint64_t)arc4random() << 32) | (uint64_t)arc4random();
    if (gSessionId == 0) gSessionId = 1;
    gMonoStartNs = NowNs(CLOCK_MONOTONIC);
    gWallStartNs = NowNs(CLOCK_REALTIME);
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    formatter.dateFormat = @"yyyyMMdd_HHmmss'Z'";
    gSessionStamp = [formatter stringFromDate:[NSDate date]];
    gProbeDirectory = CreateProbeDirectory();
    if (!gProbeDirectory) {
        NSLog(@"[8bp-probe] no output directory; probe not started");
        return;
    }
    EightBallV7Configure(gProbeDirectory, gSessionStamp, gSessionId);
    WriteSessionInfo();

    gWriterQueue = dispatch_queue_create("com.eightball.probe.writer", DISPATCH_QUEUE_SERIAL);
    dispatch_sync(gWriterQueue, ^{
        if (!OpenNextTraceFile()) {
            NSLog(@"[8bp-probe] could not create first trace file");
        }
    });
    gWriterTimer = MakeTimer(gWriterQueue, 250ULL * 1000ULL * 1000ULL, 10ULL * 1000ULL * 1000ULL, ^{
        DrainRing();
    });

    self.sampleTimer = [NSTimer timerWithTimeInterval:1.0 / (double)kProbeSampleHz
                                               target:self
                                             selector:@selector(sampleTick:)
                                             userInfo:nil
                                              repeats:YES];
    self.sampleTimer.tolerance = 0.0005;
    [[NSRunLoop mainRunLoop] addTimer:self.sampleTimer forMode:NSRunLoopCommonModes];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(flushNow)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(flushNow)
                                                 name:UIApplicationWillTerminateNotification
                                               object:nil];
    EightBallV7InstallOverlay();
    NSLog(@"[8bp-probe] started session %016llx -> %@/%@, %.0f Hz",
          (unsigned long long)gSessionId, gProbeDirectory, gSessionStamp, 1.0 / self.sampleTimer.timeInterval);
}

- (void)sampleTick:(NSTimer *)timer {
    (void)timer;
    ProduceSample();
}

- (void)flushNow {
    if (!gWriterQueue) return;
    dispatch_sync(gWriterQueue, ^{
        FlushAndSync();
        NSLog(@"[8bp-probe] flushed %llu records, dropped %llu, file errors %u",
              (unsigned long long)gRecordsWritten,
              (unsigned long long)gDropped.load(std::memory_order_relaxed), gFileErrors);
    });
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.sampleTimer invalidate];
    if (gWriterTimer) {
        dispatch_source_cancel(gWriterTimer);
        gWriterTimer = nil;
    }
    if (gWriterQueue) {
        dispatch_sync(gWriterQueue, ^{ FlushAndSync(); CloseCurrentFile(); });
    }
}

@end

__attribute__((constructor))
static void EightBallDynamicProbeInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        EightBallDynamicProbe *probe = [[EightBallDynamicProbe alloc] init];
        [probe start];
    });
}
