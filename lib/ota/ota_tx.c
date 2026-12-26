#include "ota_tx.h"
#include <string.h>

static void write_u32(uint8_t* p, uint32_t value){
    p[0] = value; 
    p[1] = value >> 8; 
    p[2] = value >> 16; 
    p[3] = value >> 24; 
}

void ota_tx_init(ota_tx_t *tx, const uint8_t *image, uint32_t size){
    *tx = (ota_tx_t) {0}; 
    tx->image = image; 
    tx->size = size; 

    size_t chunks = size / OTA_CHUNK;
    if(size % OTA_CHUNK != 0) chunks ++; 

    if(size == 0 || chunks > 65535){
        tx->state = OTA_TX_FAILED; 
        tx->error = OTA_ERR_SIZE;
        return; 
    }
    tx->crc = ota_crc32(tx->crc, tx->image, tx->size); 
    tx->state = OTA_TX_START; 
}

bool ota_tx_poll(ota_tx_t *tx, uint32_t now_ms, packet_t *out){
    if(tx->state == OTA_TX_DONE || tx->state == OTA_TX_FAILED)
        return false;
    if(tx->waiting && (now_ms - tx->sent_ms) < OTA_TX_RETRY_MS)
        return false; 

    uint32_t limit = (tx->state == OTA_TX_START) ? OTA_TX_START_TRIES : OTA_TX_TRIES; 
    if(tx->tries >= limit){
        tx->state = OTA_TX_FAILED; 
        tx->error = OTA_ERR_TIMEOUT;
        return false; 
    }

    *out = (packet_t) {0}; 

    switch (tx->state) {
        case OTA_TX_START: 
            out->type = OTA_START; 
            out->len = 8;
            write_u32(out->data, tx->size);    
            write_u32(out->data + 4, tx->crc);
            break; 
        case OTA_TX_DATA: 
            uint32_t addr = tx->next * OTA_CHUNK; 
            uint32_t left = tx->size - addr; 
            out->type = OTA_DATA;
            out->seq = tx->next; 
            out->len = (left < OTA_CHUNK) ? left : OTA_CHUNK;
            memcpy(out->data, tx->image + addr, out->len); 
            break; 
        case OTA_TX_END:
            out->type = OTA_END;
            break;
    }
    tx->tries++; 
    tx->sent_ms = now_ms;
    tx->waiting = true; 
    return true; 
}

void ota_tx_reply(ota_tx_t *tx, const packet_t *in){
    if(tx->waiting == false) return; 
    if(tx->state == OTA_TX_DONE || tx->state == OTA_TX_FAILED) return; 
    if(!(in->type == OTA_ACK || in->type == OTA_NAK)) return; 

    uint8_t sent = 0; uint16_t seq = 0; 
    switch (tx->state) {
        case OTA_TX_START:
            sent = OTA_START; 
            seq = 0; 
            break;
        case OTA_TX_DATA: 
            sent = OTA_DATA; 
            seq = tx->next; 
            break;
        case OTA_TX_END:
            sent = OTA_END;
            seq = 0; 
            break;
    }

    if(in->len < 1 || in->data[0] != sent || in->seq != seq)
        return;

    if(in->type == OTA_NAK){
        tx->state = OTA_TX_FAILED; 
        tx->error = in->data[1];
        return; 
    }

    tx->waiting = false; 
    tx->tries = 0; 

    switch (tx->state) {
        case OTA_TX_START:
            tx->state = OTA_TX_DATA; 
            break;
        case OTA_TX_DATA:  
            tx->next++; 
            if (tx->next * OTA_CHUNK >= tx->size) {
                tx->state = OTA_TX_END; 
            }
            break;
        case OTA_TX_END:
            tx->state = OTA_TX_DONE; 
            break;
    }
}