#include <stdint.h>
#include <stddef.h>
int32_t island_start_view(const char *path);
int32_t island_read(int32_t fd, uint8_t *bytes, size_t size);
int32_t island_write(int32_t fd, const uint8_t *bytes, size_t size);
