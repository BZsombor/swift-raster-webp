// Decodes a file in steps with libwebp's `WebPIDecoder`, as the reference for decoding a file
// that is still arriving. It is a test oracle and is never part of the package.
//
// usage: incremental-oracle <step> <runs> <file.webp>
//
// The program prints one line: the shortest time in milliseconds of decoding the whole file at
// once and of decoding it in steps of <step> bytes, and then the number of rows that are visible
// after 10%, 25%, 50%, 75% and 90% of the file, when it arrives in steps of 1%.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <webp/decode.h>

static double now(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return time.tv_sec * 1e3 + time.tv_nsec * 1e-6;
}

// Decodes the file in steps and returns the time in milliseconds, or a negative number.
static double decode_in_steps(const uint8_t *bytes, size_t size, size_t step) {
    double start = now();
    WebPIDecoder *decoder = WebPINewRGB(MODE_RGBA, NULL, 0, 0);
    VP8StatusCode status = VP8_STATUS_SUSPENDED;
    for (size_t end = 0; end < size && status == VP8_STATUS_SUSPENDED;) {
        end = size - end > step ? end + step : size;
        status = WebPIUpdate(decoder, bytes, end);
    }
    WebPIDelete(decoder);
    return status == VP8_STATUS_OK ? now() - start : -1;
}

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    const size_t step = (size_t)atol(argv[1]);
    const int runs = atoi(argv[2]);
    FILE *file = fopen(argv[3], "rb");
    if (!file || step == 0) return 2;
    fseek(file, 0, SEEK_END);
    const size_t size = (size_t)ftell(file);
    fseek(file, 0, SEEK_SET);
    uint8_t *bytes = malloc(size);
    if (!bytes || fread(bytes, 1, size, file) != size) return 1;
    fclose(file);

    double at_once = 1e9, in_steps = 1e9;
    for (int run = 0; run < runs; run++) {
        int width, height;
        double start = now();
        uint8_t *pixels = WebPDecodeRGBA(bytes, size, &width, &height);
        double time = now() - start;
        if (!pixels) return 1;
        WebPFree(pixels);
        if (time < at_once) at_once = time;

        time = decode_in_steps(bytes, size, step);
        if (time < 0) return 1;
        if (time < in_steps) in_steps = time;
    }
    printf("%f %f", at_once, in_steps);

    WebPIDecoder *decoder = WebPINewRGB(MODE_RGBA, NULL, 0, 0);
    for (size_t percent = 1; percent <= 90; percent++) {
        WebPIUpdate(decoder, bytes, size * percent / 100);
        if (percent == 10 || percent == 25 || percent == 50 || percent == 75 || percent == 90) {
            int last_row = 0;
            if (!WebPIDecGetRGB(decoder, &last_row, NULL, NULL, NULL)) last_row = 0;
            printf(" %d", last_row);
        }
    }
    printf("\n");
    WebPIDelete(decoder);
    free(bytes);
    return 0;
}
