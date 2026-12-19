#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint64_t last, changed, down;
    unsigned baseline, count;
    bool candidate, pressed, waitRelease;
} PlTouch;

// Return the duration once, on debounced release. Never count gaps as touch.
static inline uint64_t pl_touch_sample(PlTouch *t, uint64_t now, unsigned sample) {
    if (!sample || (t->last && now-t->last>100)) {
        if (t->count==80) t->waitRelease=true;
        else t->count=t->baseline=0;
        t->pressed=t->candidate=false;
        t->last=0;
        if (!sample) return 0;
    }
    t->last=now;
    if (t->count<80) {
        t->baseline=(t->baseline*t->count+sample)/(t->count+1);
        ++t->count;
        return 0;
    }
    if (t->waitRelease) {
        if (sample*100u>=t->baseline*88u) t->waitRelease=false;
        return 0;
    }
    bool candidate=sample*100u<t->baseline*(t->candidate?88u:77u);
    if (!candidate && !t->pressed) t->baseline=(t->baseline*63u+sample+32u)/64u;
    if (candidate!=t->candidate) {
        t->candidate=candidate;
        t->changed=now;
    }
    if (candidate==t->pressed || now-t->changed<80) return 0;
    t->pressed=candidate;
    if (!candidate) return now-t->down;
    t->down=now;
    return 0;
}
