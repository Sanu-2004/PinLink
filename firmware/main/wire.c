#include "wire.h"
#include <string.h>

PlRequestOrder pl_request_order(uint16_t last, uint16_t incoming) {
    if (!incoming || incoming < last) return REQUEST_OLD;
    return incoming == last ? REQUEST_DUPLICATE : REQUEST_NEXT;
}

static uint16_t get16(const uint8_t *b) {
    return (uint16_t)(b[0] | (b[1] << 8));
}
static void put16(uint8_t *b, unsigned value) {
    b[0] = value & 255;
    b[1] = (value >> 8) & 255;
}

PlWireStatus pl_receive(PlReceiver *r, const uint8_t *f, size_t size, uint64_t now) {
    if (size <= PL_HEADER || size > PL_FRAME || f[0] != 0xa1) goto bad;
    uint16_t id = get16(f + 1), length = get16(f + 3), index = get16(f + 5), count = get16(f + 7);
    if (!length || length > PL_MESSAGE || !count || count > length || index >= count) goto bad;
    const size_t part = size - PL_HEADER;
    if (r->next && now - r->last > PL_FRAME_TIMEOUT) r->next = 0;
    if (r->next && r->id == id && r->length == length && r->count == count &&
        index + 1 == r->next && r->previous == part &&
        memcmp(r->data + r->size-part, f+PL_HEADER, part) == 0) return WIRE_PENDING;
    if (!index) {
        r->id = id;
        r->length = length;
        r->count = count;
        r->size = r->next = 0;
    }
    if (r->id != id || r->length != length || r->count != count || index != r->next ||
        r->size + part + count-index-1 > length) goto bad;
    memcpy(r->data + r->size, f + PL_HEADER, part);
    r->size += part;
    r->previous = part;
    r->last = now;
    if (++r->next != r->count) return WIRE_PENDING;
    if (r->size != r->length || !pl_json_encoding(r->data, r->size)) goto bad;
    r->data[r->size] = 0;
    r->next = 0;
    return WIRE_COMPLETE;
bad:
    r->next = 0;
    return WIRE_BAD;
}

size_t pl_frame(uint8_t *dest, const uint8_t *data, uint16_t length, uint16_t id,
                uint16_t index, uint16_t capacity) {
    if (!length || length > PL_MESSAGE || capacity <= PL_HEADER || capacity > PL_FRAME) return 0;
    const unsigned chunk = capacity - PL_HEADER;
    const unsigned count = (length + chunk - 1) / chunk;
    if (index >= count) return 0;
    const unsigned offset = index * chunk;
    const unsigned remaining = length - offset;
    const unsigned part = remaining < chunk ? remaining : chunk;
    dest[0] = 0xa1;
    put16(dest + 1, id);
    put16(dest + 3, length);
    put16(dest + 5, index);
    put16(dest + 7, count);
    memcpy(dest + PL_HEADER, data + offset, part);
    return PL_HEADER + part;
}

bool pl_json_encoding(const uint8_t *bytes, size_t size) {
    unsigned depth = 0;
    bool quoted = false, escaped = false;
    for (size_t i = 0; i < size; ++i) {
        unsigned c = bytes[i];
        if (c == 0) return false;
        if (c >= 0x80) {
            unsigned tails, value, minimum;
            if (c >= 0xc2 && c <= 0xdf) { tails = 1; value = c & 31; minimum = 128; }
            else if (c <= 0xef && c >= 0xe0) { tails = 2; value = c & 15; minimum = 2048; }
            else if (c <= 0xf4 && c >= 0xf0) { tails = 3; value = c & 7; minimum = 65536; }
            else return false;
            if (i + tails >= size) return false;
            while (tails--) {
                c = bytes[++i];
                if ((c & 0xc0) != 0x80) return false;
                value = (value << 6) | (c & 63);
            }
            if (value < minimum || value >= 0x110000 || (value >= 0xd800 && value <= 0xdfff))
                return false;
            if (!quoted || escaped) return false;
            continue;
        }
        if (quoted) {
            if (c < 32) return false;
            if (escaped) {
                if (c == 'u' && i+4 < size && memcmp(bytes+i+1, "0000", 4) == 0) return false;
                escaped = false;
            } else if (c == '\\') escaped = true;
            else if (c == '"') quoted = false;
        } else if (c == '"') quoted = true;
        else if (c == '[' || c == '{') {
            if (++depth > 24) return false;
        } else if (c == ']' || c == '}') {
            if (!depth) return false;
            depth--;
        }
    }
    return !depth && !quoted;
}

uint32_t pl_crc32(const void *data, size_t length) {
    const uint8_t *bytes = data;
    uint32_t crc = UINT32_MAX;
    while (length--) {
        crc ^= *bytes++;
        for (unsigned i = 0; i < 8; ++i)
            crc = (crc >> 1) ^ ((crc & 1) ? UINT32_C(0xedb88320) : 0);
    }
    return ~crc;
}
