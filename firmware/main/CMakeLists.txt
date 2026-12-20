idf_component_register(SRCS "core.c" "automation.c" "wire.c" "config.c" "network.c" "telegram.c" "remote.c" "device.c" "ble.c"
                       INCLUDE_DIRS "."
                       REQUIRES esp_wifi esp_netif esp_event lwip esp_http_client mbedtls bt bootloader_support nvs_flash esp_timer esp_driver_gpio esp_driver_ledc
                                esp_driver_uart esp_adc driver json esp_hw_support)
