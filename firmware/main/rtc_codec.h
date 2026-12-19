#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <time.h>

static inline uint8_t pl_bcd(unsigned n) { return (n / 10)*16 + n%10; }

// UTC only, 24-hour register format. Reject oscillator-stop and century bits.
static inline uint64_t pl_rtc_decode(const uint8_t data[7], uint8_t status) {
    if (status & 0x80) return 0;
    unsigned v[7];
    for (unsigned i=0;i<7;i++) {
        if ((data[i]&15)>9 || data[i]>0x99) return 0;
        v[i]=10*(data[i]>>4)+(data[i]&15);
    }
    if (v[0]>59 || v[1]>59 || v[2]>23 || !v[3] || v[3]>7 ||
        !v[4] || !v[5] || v[5]>12 || v[6]<24) return 0;
    static const unsigned lengths[]={31,28,31,30,31,30,31,31,30,31,30,31};
    unsigned days=19723; // 2024-01-01 since Unix epoch
    for (unsigned year=24;year<v[6];year++) days+=365+(year%4==0);
    for (unsigned month=1;month<=v[5];month++) {
        unsigned length=lengths[month-1]+(month==2 && v[6]%4==0);
        if (month==v[5]) {
            if (v[4]>length) return 0;
            days+=v[4]-1;
        } else days+=length;
    }
    return (((uint64_t)days*24+v[2])*60+v[1])*60000+v[0]*1000;
}
