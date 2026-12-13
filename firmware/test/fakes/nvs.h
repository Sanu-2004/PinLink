#ifndef MOCK_NVS_H
#define MOCK_NVS_H
#include <stddef.h>
typedef int esp_err_t;
typedef int nvs_open_mode_t;
typedef int nvs_handle_t;
enum { ESP_OK=0, ESP_FAIL=-1, ESP_ERR_NVS_NOT_FOUND=1, NVS_READWRITE=2 };
esp_err_t nvs_open(const char *, nvs_open_mode_t, nvs_handle_t *);
esp_err_t nvs_set_blob(nvs_handle_t,const char *,const void *,size_t);
esp_err_t nvs_get_blob(nvs_handle_t,const char *,void *,size_t *);
esp_err_t nvs_erase_key(nvs_handle_t,const char *);
esp_err_t nvs_commit(nvs_handle_t);
void nvs_close(nvs_handle_t);
#endif
