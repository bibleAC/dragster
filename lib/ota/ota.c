#include "ota.h"

static uint32_t read_u32(const uint8_t *p){
    return (uint32_t) p[0]        | 
           (uint32_t) p[1] << 8   | 
           (uint32_t) p[2] << 16  |
           (uint32_t) p[3] << 24; 
}

static uint8_t  handle_start(ota_rx_t *rx, const packet_t *in){
    if(rx->busy) return OTA_ERR_BUSY; 
    if(in->len != 8) return OTA_ERR_LEN; 

    uint32_t size = read_u32(in->data); 
    uint32_t crc  = read_u32(in->data + 4); 
    if(size == 0 || size > rx->flash->capacity) 
        return OTA_ERR_SIZE; 

    if(rx->state == OTA_RECEIVING && 
        rx->size == size && 
        rx->crc == crc && 
        rx->received == 0     
    ) return 0; 

    rx->state = OTA_IDLE; 
    if(rx->flash->erase(rx->flash->ctx, size) == false)
        return OTA_ERR_FLASH; 
    
    rx->size = size; 
    rx->crc = crc; 
    rx->next = 0; 
    rx->received = 0; 
    rx->state = OTA_RECEIVING; 
    return 0; 
}

static uint8_t  handle_data(ota_rx_t *rx, const packet_t *in){
    if (rx->state != OTA_RECEIVING)
        return OTA_ERR_STATE; 
    if(in->seq < rx->next)
        return 0; 
    if(in->seq > rx->next)
        return OTA_ERR_SEQ; 

    uint32_t left = rx->size - rx->received; 
    if(left == 0)
        return OTA_ERR_SEQ; 
    
    uint32_t expected = (left < OTA_CHUNK) ? left : OTA_CHUNK; 
    if(in->len != expected)
        return OTA_ERR_LEN;

    if(rx->flash->write(rx->flash->ctx, rx->received, in->data, in->len) == 0){
        rx->state = OTA_IDLE; 
        return OTA_ERR_FLASH;
    }

    rx->received += in->len; 
    rx->next++; 
    return 0; 
}

static uint8_t  handle_end(ota_rx_t *rx){
    if(rx->state == OTA_READY) 
        return 0; 
    if(rx->state != OTA_RECEIVING)
        return OTA_ERR_STATE; 
    if(rx->received != rx->size)
        return OTA_ERR_SIZE; 
    
    static uint8_t buf[256];
    uint32_t crc = 0; 
    uint32_t addr = 0; 
    while(addr < rx->size){
        uint32_t n = ((rx->size - addr) < sizeof(buf)) ? (rx->size - addr) : sizeof(buf); 
        if(rx->flash->read(rx->flash->ctx, addr, buf, n) == 0){
            rx->state = OTA_IDLE; 
            return OTA_ERR_FLASH; 
        }
        crc = ota_crc32(crc, buf, n); 
        addr += n; 
    }

    if(crc != rx->crc){
        rx->state = OTA_IDLE; 
        return OTA_ERR_CRC; 
    }

    rx->state = OTA_READY; 
    return 0; 
}

uint32_t ota_crc32(uint32_t crc, const uint8_t *data, size_t n){
    crc = ~crc; 
    for(size_t i = 0; i < n ; i++){
        crc ^= data[i];
        for (size_t bit = 0; bit < 8; bit++){
            bool was_one = (crc & 1) == 1; 
            crc >>= 1; 
            if(was_one) crc ^= 0xEDB88320;  
        }
    }
    return ~crc; 
}

void ota_init(ota_rx_t *rx, const ota_flash_t *flash){
    *rx = (ota_rx_t) {0};
    rx->flash = flash; 
    rx->state = OTA_IDLE;  
}

bool ota_handle(ota_rx_t *rx, const packet_t *in, packet_t *reply){
    uint8_t err = 0; 
    switch (in->type) {
        case OTA_START:
            err = handle_start(rx, in); 
            break; 
        case OTA_DATA: 
            err = handle_data(rx, in); 
            break; 
        case OTA_END:
            err = handle_end(rx); 
            break; 
        case OTA_ABORT: 
            rx->state = OTA_IDLE; 
            break; 
        default:
            return false;
    }
    reply->seq = in->seq;
    reply->data[0] = in->type; 

    if(err == 0){
        reply->type = OTA_ACK;
        reply->len = 1;  
    } else {
        reply->type = OTA_NAK; 
        reply->len = 2; 
        reply->data[1] = err; 
    }
    return true;
}

