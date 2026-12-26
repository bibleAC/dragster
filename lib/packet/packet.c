#include "packet.h"
#include <string.h>

static uint16_t crc_add(uint16_t crc, uint8_t byte) {
    crc ^= (uint16_t) (byte << 8);
    for (int i = 0; i < 8; i++) {
        if (crc & 0x8000) crc = (uint16_t) ((crc << 1) ^ 0x1021);
        else              crc = (uint16_t) (crc << 1);
    }
    return crc;
}

uint16_t packet_crc16(const uint8_t *data, size_t n) { 
    uint16_t crc = 0xFFFF; 
    for(size_t i = 0; i < n; i++){
        crc = crc_add(crc, data[i]); 
    }
    return crc; 
}

size_t packet_encode(uint8_t *out, const packet_t *p) { 
    if(p->len > PACKET_MAX_DATA) return 0; 
    // Make the header
    const uint8_t header[] = {
        [0] = PACKET_SYNC0,
        [1] = PACKET_SYNC1, 
        [2] = p->type,
        [3] = p->seq & 0xFF,
        [4] = p->seq >> 8,
        [5] = p->len
    };
    size_t header_size = sizeof(header); 
    memcpy(out, header, header_size); 
    
    // Copy the data 
    for (int i = 0; i < p->len; i++) {
        out[header_size + i] = (uint8_t) p->data[i]; 
    }

    // CRC
    size_t end = header_size + p->len; 
    uint16_t crc = packet_crc16(out + 2, end - 2);
    out[end] = crc & 0xFF;
    out[end + 1] = crc >> 8;    
    
    return end + 2; 
}

enum crc_state{
    STATE_SYNC0,
    STATE_SYNC1,
    STATE_TYPE,
    STATE_SEQ_LOW,
    STATE_SEQ_HIGH,
    STATE_LEN,
    STATE_DATA,
    STATE_CRC_LOW,
    STATE_CRC_HIGH
};

void packet_parser_init(packet_parser_t *ps) { 
    ps->state = STATE_SYNC0; 
}

bool packet_parse(packet_parser_t *ps, uint8_t byte) { 
    switch (ps->state) {
        case STATE_SYNC0:
            if(byte == 0xA5) ps->state = STATE_SYNC1;
            break; 
        case STATE_SYNC1:
            if(byte == 0x5A) {
                ps->state = STATE_TYPE;
                ps->crc = 0xFFFF; 
            } else if(byte == 0xA5) ps->state = STATE_SYNC1;
            else ps->state = STATE_SYNC0;
            break; 
        case STATE_TYPE:
            ps->pkt.type = byte; 
            ps->crc = crc_add(ps->crc, byte); 
            ps->state = STATE_SEQ_LOW;
            break; 
        case STATE_SEQ_LOW:
            ps->pkt.seq = byte; 
            ps->crc = crc_add(ps->crc, byte);
            ps->state = STATE_SEQ_HIGH;
            break; 
        case STATE_SEQ_HIGH:
            ps->pkt.seq |= byte << 8; 
            ps->crc = crc_add(ps->crc, byte);
            ps->state = STATE_LEN; 
            break; 
        case STATE_LEN:
            if(byte > PACKET_MAX_DATA){
                ps->bad++; 
                ps->state = STATE_SYNC0;
                return 0; 
            }
            ps->pkt.len = byte;
            ps->pos = 0;
            ps->crc = crc_add(ps->crc, byte); 
            ps->state = (byte == 0)?STATE_CRC_LOW:STATE_DATA; 
            break; 
        case STATE_DATA:
            ps->pkt.data[ps->pos++] = byte;
            ps->crc = crc_add(ps->crc, byte); 
            if(ps->pos == ps->pkt.len) 
                ps->state = STATE_CRC_LOW;
            break; 
        case STATE_CRC_LOW:
            if(byte == (ps->crc & 0xFF)){
                ps->state = STATE_CRC_HIGH; 
            } else {
                ps->bad++; 
                ps->state = STATE_SYNC0; 
            }
            break; 
        case STATE_CRC_HIGH:
            ps->state = STATE_SYNC0; 
            if(byte == (ps->crc >> 8)){
                return true; 
            } else ps->bad ++; 
            break; 
    }
    return 0; 
}

