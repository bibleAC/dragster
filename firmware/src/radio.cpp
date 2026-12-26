#include "arduino_freertos.h"
#include "app.h"
#include "ota_flash.h"

static uint8_t receive_buf[1024];
static packet_parser_t packet_parser;
static ota_rx_t ota_receiver;

void radio_task(void *args) {
    (void) args;
    Serial1.addMemoryForRead(receive_buf, sizeof(receive_buf));
    Serial1.begin(115200);
    packet_parser_init(&packet_parser);
    ota_init(&ota_receiver, &ota_flash);
    TickType_t last_byte_time = xTaskGetTickCount();

    while(true) {
        while(Serial1.available()) {
            uint8_t byte = Serial1.read();
            last_byte_time = xTaskGetTickCount();
            if(packet_parse(&packet_parser, byte)) {
                packet_t reply;
                if(ota_handle(
                       &ota_receiver,
                       &packet_parser.pkt,
                       &reply
                   )) {
                    uint8_t out[PACKET_MAX_BYTES];
                    size_t n = packet_encode(out, &reply);
                    Serial1.write(out, n);
                }
            }
        }
        if(xTaskGetTickCount() - last_byte_time > pdMS_TO_TICKS(50)) {
            packet_parser_init(&packet_parser);
        }
        vTaskDelay(pdMS_TO_TICKS(2));
    }
}