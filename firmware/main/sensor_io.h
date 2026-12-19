#pragma once
#include "sensor_codec.h"
#include "esp_rom_sys.h"


// One producer and one worker. Each request owns its pin leases until completion.
typedef struct { PlSensor sensor; unsigned slot; bool finish; } SensorRequest;
typedef struct { PlReading data; bool converting; } SensorReply;
static QueueHandle_t sensorRequests, sensorReplies;
static TaskHandle_t sensorTask;
static uint64_t dueSensor[PL_SENSORS], quietUntil;
static bool converting[PL_SENSORS], sampling;
static unsigned currentSensor;

static int measure_level(int pin,int level,unsigned timeout) {
    int64_t start=esp_timer_get_time();
    while (gpio_get_level(pin)==level) {
        if (esp_timer_get_time()-start>=timeout) return -1;
    }
    return esp_timer_get_time()-start;
}

static bool ultrasonic(const PlSensor *s,PlReading *out) {
    gpio_set_level(s->a,0);
    if (gpio_set_direction(s->a,GPIO_MODE_OUTPUT)!=ESP_OK ||
        gpio_set_direction(s->b,GPIO_MODE_INPUT)!=ESP_OK || gpio_get_level(s->b)) return false;
    esp_rom_delay_us(3);
    gpio_set_level(s->a,1);
    esp_rom_delay_us(10);
    gpio_set_level(s->a,0);
    if (measure_level(s->b,0,3000)<0) return false;
    int pulse=measure_level(s->b,1,25000);
    return pl_echo(pulse,out);
}

static bool read_dht(const PlSensor *s,PlReading *out) {
    gpio_set_level(s->a,0);
    if (gpio_set_direction(s->a,GPIO_MODE_INPUT_OUTPUT_OD)!=ESP_OK) return false;
    vTaskDelay(pdMS_TO_TICKS(s->type==DHT11_SENSOR?20:2));
    gpio_set_level(s->a,1);
    if (measure_level(s->a,1,150)<0 || measure_level(s->a,0,150)<40 ||
        measure_level(s->a,1,150)<40) return false;
    uint8_t d[5]={0};
    for (unsigned i=0;i<40;i++) {
        if (measure_level(s->a,0,110)<15) return false;
        int high=measure_level(s->a,1,120);
        if (high<10) return false;
        d[i/8]=(d[i/8]<<1)|(high>48);
    }
    return pl_dht(d,s->type==DHT22_SENSOR,out);
}

static int ow_bit(int pin,int bit) {
    gpio_set_level(pin,0);
    esp_rom_delay_us(bit?4:62);
    gpio_set_level(pin,1);
    esp_rom_delay_us(bit?8:4);
    int sampled=gpio_get_level(pin);
    if (bit) esp_rom_delay_us(55);
    return sampled;
}
static void ow_byte(int pin,uint8_t b) {
    for (unsigned i=0;i<8;i++) ow_bit(pin,(b>>i)&1);
}
static bool ds18(const PlSensor *s,bool finish,SensorReply *reply) {
    int pin=s->a;
    gpio_set_level(pin,1);
    if (gpio_set_direction(pin,GPIO_MODE_INPUT_OUTPUT_OD)!=ESP_OK) return false;
    esp_rom_delay_us(10);
    if (!gpio_get_level(pin)) return false;
    gpio_set_level(pin,0); esp_rom_delay_us(500);
    gpio_set_level(pin,1); esp_rom_delay_us(70);
    if (gpio_get_level(pin)) return false;
    esp_rom_delay_us(420);
    if (!gpio_get_level(pin)) return false;
    ow_byte(pin,s->rom[0]?0x55:0xcc);
    if (s->rom[0]) for (unsigned i=0;i<8;i++) ow_byte(pin,s->rom[i]);
    ow_byte(pin,finish?0xbe:0x44);
    if (!finish) { reply->converting=true; return true; }
    uint8_t data[9]={0};
    for (unsigned i=0;i<72;i++) data[i/8]|=ow_bit(pin,1)<<(i%8);
    int raw=(int16_t)(data[0]|(data[1]<<8));
    if (pl_crc8(data,9) || data[5]!=0xff || raw< -880 || raw>2000 || raw==1360) return false;
    reply->data.values[TEMPERATURE]=raw*10/16;
    return true;
}

static bool bus_read(unsigned addr,uint8_t reg,uint8_t *out,size_t size) {
    return i2c_master_write_read_device(0,addr,&reg,1,out,size,10)==ESP_OK;
}
static bool bus_write(unsigned addr,uint8_t reg,uint8_t value) {
    uint8_t d[]={reg,value};
    return i2c_master_write_to_device(0,addr,d,2,10)==ESP_OK;
}

// Bosch BME280 floating-point compensation using the sensor's factory trims.
static bool bme280(unsigned addr,PlReading *out) {
    uint8_t id,t[26],h[7],d[8],busy;
    if (!bus_read(addr,0xd0,&id,1) || id!=0x60 || !bus_read(addr,0x88,t,26) ||
        !bus_read(addr,0xe1,h,7) || !bus_write(addr,0xf2,1) || !bus_write(addr,0xf4,0x25)) return false;
    vTaskDelay(pdMS_TO_TICKS(15));
    if (!bus_read(addr,0xf3,&busy,1) || (busy&9) || !bus_read(addr,0xf7,d,8)) return false;
    return pl_bme_compensate(t,h,d,out);
}

static bool bus_sensor(const PlSensor *s,bool finish,SensorReply *reply) {
    i2c_config_t cfg={.mode=I2C_MODE_MASTER,.sda_io_num=s->a,.scl_io_num=s->b,.master.clk_speed=100000};
    if (i2c_param_config(0,&cfg)!=ESP_OK || i2c_driver_install(0,I2C_MODE_MASTER,0,0,0)!=ESP_OK)
        return false;
    bool ok;
    if (s->type==BME_SENSOR) ok=bme280(s->address,&reply->data);
    else if (!finish) {
        uint8_t oneShot=0x20;
        ok=i2c_master_write_to_device(0,s->address,&oneShot,1,10)==ESP_OK;
        reply->converting=ok;
    } else {
        uint8_t data[2];
        ok=i2c_master_read_from_device(0,s->address,data,2,10)==ESP_OK;
        if (ok) {
            int raw=data[0]*256+data[1];
            ok=raw!=65535;
            reply->data.values[LUX]=(raw*5+3)/6;
        }
    }
    i2c_driver_delete(0);
    return ok;
}

static void sensor_worker(void *unused) {
    SensorRequest job;
    for (;;) {
        if (!xQueueReceive(sensorRequests,&job,portMAX_DELAY)) continue;
        SensorReply result={0};
        const PlSensor *s=&job.sensor;
        bool ok=false;
        switch (s->type) {
        case HCSR04: ok=ultrasonic(s,&result.data); break;
        case DHT11_SENSOR: case DHT22_SENSOR: ok=read_dht(s,&result.data); break;
        case DS18_SENSOR: ok=ds18(s,job.finish,&result); break;
        case BME_SENSOR: case BH_SENSOR: ok=bus_sensor(s,job.finish,&result); break;
        }
        // Reset defaults may enable a pull-up. Leave signal lines undriven.
        gpio_reset_pin(s->a);
        gpio_set_pull_mode(s->a,GPIO_FLOATING);
        if (s->type==HCSR04 || s->type>=BH_SENSOR) {
            gpio_reset_pin(s->b);
            if (s->b<34) gpio_set_pull_mode(s->b,GPIO_FLOATING);
        }
        result.data.valid=ok;
        result.data.sampled=pl_now();
        xQueueSend(sensorReplies,&result,portMAX_DELAY);
    }
}

static bool sensor_init(void) {
    sensorRequests=xQueueCreate(1,sizeof(SensorRequest));
    sensorReplies=xQueueCreate(1,sizeof(SensorReply));
    return sensorRequests && sensorReplies &&
        xTaskCreatePinnedToCore(sensor_worker,"sensors",4096,NULL,4,&sensorTask,1)==pdPASS;
}
static void sensor_tick(uint64_t now) {
    SensorReply reply;
    if (sampling && xQueueReceive(sensorReplies,&reply,0)) {
        unsigned i=currentSensor;
        const PlSensor *s=&pl_core.config.sensors[i];
        reply.data.sampled=now;
        if (!reply.converting) pl_core.readings[i]=reply.data;
        converting[i]=reply.converting;
        dueSensor[i]=now+(reply.converting ? (s->type==DS18_SENSOR?760:185) : s->interval);
        sampling=false;
    }
    if (sampling || now<quietUntil || pl_core.critical) return;
    for (unsigned k=1;k<=PL_SENSORS;k++) {
        unsigned i=(currentSensor+k)%PL_SENSORS;
        const PlSensor *s=&pl_core.config.sensors[i];
        if (!s->type || now<dueSensor[i]) continue;
        SensorRequest job={.sensor=*s,.finish=converting[i]};
        if (xQueueSend(sensorRequests,&job,0)) { sampling=true; currentSensor=i; }
        else pl_critical(&pl_core);
        return;
    }
}
