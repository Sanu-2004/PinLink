#ifndef PINLINK_WIRE_H
#define PINLINK_WIRE_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#define PL_HEADER 9
#define PL_MESSAGE 16384
#define PL_FRAME 244
#define PL_FRAME_TIMEOUT 15000

typedef struct {
    uint8_t data[PL_MESSAGE + 1];
    uint16_t id, length, count, next, size, previous;
    uint64_t last;
} PlReceiver;
typedef enum { WIRE_BAD, WIRE_PENDING, WIRE_COMPLETE } PlWireStatus;
typedef enum { REQUEST_OLD, REQUEST_DUPLICATE, REQUEST_NEXT } PlRequestOrder;
PlRequestOrder pl_request_order(uint16_t last, uint16_t incoming);
PlWireStatus pl_receive(PlReceiver *receiver, const uint8_t *frame, size_t size, uint64_t now);
size_t pl_frame(uint8_t *dest, const uint8_t *data, uint16_t length, uint16_t id,
                uint16_t index, uint16_t capacity);
bool pl_json_encoding(const uint8_t *data, size_t length);
uint32_t pl_crc32(const void *data, size_t length);
#endif
