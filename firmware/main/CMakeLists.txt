idf_component_register(SRCS "core.c" "automation.c" "wire.c" "config.c" "device.c" "ble.c"
                       INCLUDE_DIRS "."
                       REQUIRES bt bootloader_support nvs_flash esp_timer esp_driver_gpio esp_driver_ledc
                                esp_driver_uart esp_adc driver json mbedtls esp_hw_support)
