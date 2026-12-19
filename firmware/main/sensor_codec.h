#pragma once
#include "core.h"

static inline uint8_t pl_crc8(const uint8_t *data,unsigned n) {
    unsigned crc=0;
    while (n--) {
        crc^=*data++;
        for (int j=0;j<8;j++) crc=(crc>>1)^((crc&1)?0x8c:0);
    }
    return crc;
}

static inline bool pl_dht(const uint8_t d[5],bool highRes,PlReading *out) {
    if ((uint8_t)(d[0]+d[1]+d[2]+d[3])!=d[4]) return false;
    int humidity=highRes ? (d[0]<<8)+d[1] : d[0]*10+d[1];
    int temperature=highRes ? ((d[2]&127)<<8)+d[3] : d[2]*10+(d[3]&127);
    if (highRes ? d[2]&128 : d[3]&128) temperature=-temperature;
    if (humidity>1000 || temperature < -400 || temperature>800) return false;
    out->values[TEMPERATURE]=temperature;
    out->values[HUMIDITY]=humidity;
    return true;
}

#include <math.h>
static inline bool pl_echo(int pulse,PlReading *out) {
    if (pulse<116 || pulse>23200) return false;
    out->values[DISTANCE]=(pulse*10+29)/58;
    return true;
}
static unsigned word_le(const uint8_t *p) { return p[0]+256u*p[1]; }
static int signed_word(const uint8_t *p) { return (int16_t)word_le(p); }
static inline bool pl_bme_compensate(const uint8_t *t,const uint8_t *h,const uint8_t *d,PlReading *out) {
    int rawP=d[0]*4096+d[1]*16+d[2]/16, rawT=d[3]*4096+d[4]*16+d[5]/16;
    int rawH=d[6]*256+d[7];
    if (rawP==0x80000 || rawT==0x80000 || rawH==0x8000 || !word_le(t+6)) return false;
    double x=rawT/131072.0-word_le(t)/8192.0;
    double fine=8*x*signed_word(t+2)+x*x*signed_word(t+4);
    // rawT / 16384 - T1 / 1024 equals 8*x
    double temp=fine/5120.0;
    double a=fine/2-64000;
    double b=a*a*signed_word(t+16)/32768+a*signed_word(t+14)*2;
    b=b/4+signed_word(t+12)*65536.0;
    a=(1+(signed_word(t+10)*a*a/524288+signed_word(t+8)*a)/17179869184.0)*word_le(t+6);
    if (a==0) return false;
    double p=(1048576-rawP-b/4096)*6250/a;
    p+=(signed_word(t+22)*p*p/2147483648.0+p*signed_word(t+20)/32768+signed_word(t+18))/16;
    int h4=(int8_t)h[3]*16+(h[4]&15),h5=(int8_t)h[5]*16+(h[4]>>4);
    double v=fine-76800;
    double humidity=(rawH-h4*64-h5*v/16384)*(signed_word(h)/65536.0*
        (1+(int8_t)h[6]*v/67108864*(1+h[2]*v/67108864)));
    humidity*=1-t[25]*humidity/524288;
    if (!(p>=30000 && p<=110000 && temp>=-40 && temp<=85 && humidity>=-5 && humidity<=105)) return false;
    out->values[TEMPERATURE]=lround(temp*10);
    out->values[PRESSURE]=lround(p/10);
    out->values[HUMIDITY]=lround(fmin(100,fmax(0,humidity))*10);
    return true;
}
