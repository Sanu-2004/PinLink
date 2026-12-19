// Standalone ESP-IDF test image. Real monotonic time, memory-only GPIO.
#include "core.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdio.h>

static PlCore board;
static PlConfig config;
static int level[PL_PINS];
static bool configure(void *ctx, int pin, const PlPin *p) {
    (void)ctx; (void)pin; (void)p;
    return true;
}
static bool write_level(void *ctx, int pin, const PlPin *p, int value) {
    (void)ctx; (void)p;
    level[pin]=value;
    return true;
}
static bool read_level(void *ctx, int pin, const PlPin *p, int *raw, int *mv) {
    (void)ctx; (void)p;
    *raw=level[pin];
    *mv=-1;
    return true;
}
static uint64_t now_ms(void) { return esp_timer_get_time()/1000; }

static bool await_level(int pin, int value, uint64_t from, unsigned earliest, unsigned latest) {
    for (;;) {
        uint64_t now=now_ms();
        pl_tick(&board,now);
        if (board.critical || board.connected || now-from>latest) return false;
        if (level[pin]==value) {
            printf("TIMING pin=%d value=%d elapsed_ms=%u\n",pin,value,(unsigned)(now-from));
            return now-from>=earliest;
        }
        vTaskDelay(1);
    }
}

#define CHECK(x) do { if (!(x)) { printf("TIMING FAIL line=%d\n",__LINE__); return; } } while (0)
void app_main(void) {
    // Wait for the serial reader to attach after esptool resets the target.
    vTaskDelay(pdMS_TO_TICKS(3000));
    puts("TIMING START simulated GPIO, real ESP timer, no BLE or NVS");
    board.io=(PlIo){configure,write_level,read_level,NULL};
    for (int i=0;i<PL_PINS;i++) board.caps[i]=pl_capability(i,false);
    config.pins[19]=(PlPin){.mode=INPUT,.sample=10,.filter=1,.debounce=30};
    config.pins[23]=(PlPin){.mode=OUTPUT,.disconnect=AUTONOMOUS,.sample=10,.filter=1,.maxOnSeconds=1};
    config.pins[18]=config.pins[23];
    config.count=2;
    config.rules[0]=(PlRule){.id=1,.name="Edge",.enabled=true,.offline=true,.nodes=1,
        .tree={{.test=RISING,.pin=19,.end=1}},.thenCount=1,.delay=100,
        .actions={{.type=SET,.count=1,.pins={23},.values={1}}}};
    config.rules[1]=(PlRule){.id=2,.name="Interval",.enabled=true,.offline=true,.nodes=1,
        .tree={{.test=INTERVAL,.low=2,.end=1}},.thenCount=1,
        .actions={{.type=PULSE,.count=1,.pins={18},.values={1},.width=250}}};
    CHECK(pl_validate(&config,board.caps)==PL_OK);
    CHECK(pl_install(&board,&config,true));
    uint64_t start=now_ms();
    do {
        pl_tick(&board,now_ms());
        CHECK(!level[23] && !level[18] && !board.connected && !board.clockValid);
        vTaskDelay(1);
    } while (now_ms()-start<100);
    uint64_t edge=now_ms();
    level[19]=1;
    CHECK(await_level(23,1,edge,125,200));
    CHECK(await_level(23,0,board.tickTime,1000,1050));
    CHECK(await_level(18,1,start,2000,2050));
    CHECK(await_level(18,0,board.tickTime,250,300));
    CHECK(await_level(18,1,start,4000,4100));
    CHECK(await_level(18,0,board.tickTime,250,300));
    CHECK(!level[23] && !board.clockValid && !board.critical);
    puts("TIMING PASS");
}
