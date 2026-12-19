#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint32_t local;
    uint64_t utcMinute;
    unsigned zone;
} PlCalendarCursor;

static inline bool pl_advance_minute(PlCalendarCursor *cursor,unsigned zone,uint32_t local,
                                     uint64_t utcMinute,unsigned seconds,uint32_t checkpoint) {
    bool advance=cursor->local && cursor->zone==zone && cursor->utcMinute+1==utcMinute &&
                 local!=cursor->local && seconds<2 && local>checkpoint;
    *cursor=(PlCalendarCursor){.local=local,.zone=zone,.utcMinute=utcMinute};
    return advance;
}

// No persisted timestamp is trusted at boot. All elapsed values are milliseconds.
typedef struct {
    uint64_t utc, at;
    uint32_t uncertainty;
    bool discrepancy, failed;
} PlClock;

static inline bool pl_time_valid(const PlClock *clock, uint64_t now, unsigned hours) {
    return clock->utc && !clock->failed && !clock->discrepancy && now >= clock->at &&
        now - clock->at < (hours ? hours : 24) * UINT64_C(3600000);
}

static inline bool pl_clock_offer(PlClock *clock, uint64_t now, uint64_t utc,
                                  unsigned uncertainty, bool confirm) {
    if (utc < UINT64_C(1704067200000) || utc >= UINT64_C(4102444800000) ||
        !uncertainty || uncertainty > 5000 ||
        (clock->utc && now < clock->at + 2000)) return false;
    uint64_t predicted = clock->utc + now - clock->at;
    if (clock->utc && !confirm && (utc > predicted + 300000 || predicted > utc + 300000)) {
        clock->discrepancy = true;
        return false;
    }
    *clock = (PlClock){.utc=utc,.at=now,.uncertainty=uncertainty};
    return true;
}
