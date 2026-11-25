// Measures libwebp's lossless encoder and checks lossless files with libwebp's decoder, as the
// reference for the encoder. It is a test oracle and is never part of the package.
//
// usage: lossless-oracle -encode <level> <runs> <source.pam> [<output.webp>]
//        lossless-oracle -verify <source.webp> <candidate.webp>
//        lossless-oracle -version
//
// The source of the encode mode is a PAM file with four channels. Reading it needs no decoder,
// so a decoder's memory cannot hide the encoder's. The other sources are lossless WebP files.
//
// The encode mode encodes the RGBA pixels with `WebPConfigLosslessPreset(level)`, on one
// thread and with `exact`, so every pixel is kept. It prints the file size in bytes, the
// shortest encoding time in milliseconds, and the growth of the peak memory during the first
// encoding in bytes.
//
// The verify mode decodes both files with libwebp and exits with 0 when their RGBA pixels are
// identical, including the color of transparent pixels.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <webp/decode.h>
#include <webp/encode.h>

static uint8_t *read_file(const char *path, size_t *size) {
    FILE *file = fopen(path, "rb");
    if (!file) return NULL;
    fseek(file, 0, SEEK_END);
    *size = (size_t)ftell(file);
    fseek(file, 0, SEEK_SET);
    uint8_t *bytes = malloc(*size ? *size : 1);
    if (fread(bytes, 1, *size, file) != *size) {
        free(bytes);
        bytes = NULL;
    }
    fclose(file);
    return bytes;
}

// Reads the RGBA pixels of a PAM file with a depth of 4.
static uint8_t *read_pam(const char *path, int *width, int *height) {
    FILE *file = fopen(path, "rb");
    if (!file) return NULL;
    char line[256];
    int depth = 0;
    *width = *height = 0;
    while (fgets(line, sizeof line, file)) {
        sscanf(line, "WIDTH %d", width);
        sscanf(line, "HEIGHT %d", height);
        sscanf(line, "DEPTH %d", &depth);
        if (strncmp(line, "ENDHDR", 6) == 0) break;
    }
    size_t size = (size_t)*width * (size_t)*height * 4;
    uint8_t *pixels = depth == 4 && size ? malloc(size) : NULL;
    if (pixels && fread(pixels, 1, size, file) != size) {
        free(pixels);
        pixels = NULL;
    }
    fclose(file);
    return pixels;
}

static uint8_t *decode_rgba(const char *path, int *width, int *height) {
    size_t size;
    uint8_t *bytes = read_file(path, &size);
    if (!bytes) return NULL;
    uint8_t *pixels = WebPDecodeRGBA(bytes, size, width, height);
    free(bytes);
    return pixels;
}

static double now_ms(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (double)time.tv_sec * 1e3 + (double)time.tv_nsec * 1e-6;
}

// The peak resident memory of this process, in bytes.
static long long peak_memory(void) {
    struct rusage usage;
    getrusage(RUSAGE_SELF, &usage);
#ifdef __APPLE__
    return (long long)usage.ru_maxrss;
#else
    return (long long)usage.ru_maxrss * 1024;
#endif
}

static int encode(int level, int runs, const char *source, const char *output) {
    int width, height;
    uint8_t *pixels = read_pam(source, &width, &height);
    if (!pixels) return 1;

    double best = 1e300;
    size_t size = 0;
    long long growth = 0;
    for (int run = 0; run < runs; run++) {
        WebPConfig config;
        if (!WebPConfigInit(&config) || !WebPConfigLosslessPreset(&config, level)) return 1;
        config.exact = 1;
        config.thread_level = 0;

        WebPPicture picture;
        if (!WebPPictureInit(&picture)) return 1;
        picture.use_argb = 1;
        picture.width = width;
        picture.height = height;
        if (!WebPPictureImportRGBA(&picture, pixels, width * 4)) return 1;

        WebPMemoryWriter writer;
        WebPMemoryWriterInit(&writer);
        picture.writer = WebPMemoryWrite;
        picture.custom_ptr = &writer;

        long long before = peak_memory();
        double start = now_ms();
        if (!WebPEncode(&config, &picture)) return 1;
        double elapsed = now_ms() - start;
        if (run == 0) growth = peak_memory() - before;
        if (elapsed < best) best = elapsed;
        size = writer.size;

        if (output && run == 0) {
            FILE *file = fopen(output, "wb");
            if (!file || fwrite(writer.mem, 1, writer.size, file) != writer.size) return 1;
            fclose(file);
        }
        WebPMemoryWriterClear(&writer);
        WebPPictureFree(&picture);
    }

    printf("%zu\t%.3f\t%lld\n", size, best, growth);
    free(pixels);
    return 0;
}

static int verify(const char *source, const char *candidate) {
    int width, height, candidate_width, candidate_height;
    uint8_t *expected = decode_rgba(source, &width, &height);
    if (!expected) return 2;
    uint8_t *actual = decode_rgba(candidate, &candidate_width, &candidate_height);
    if (!actual) {
        printf("libwebp cannot decode %s\n", candidate);
        return 1;
    }
    if (width != candidate_width || height != candidate_height) {
        printf("size %dx%d, expected %dx%d\n", candidate_width, candidate_height, width, height);
        return 1;
    }
    size_t count = (size_t)width * height * 4;
    for (size_t index = 0; index < count; index++) {
        if (expected[index] != actual[index]) {
            size_t pixel = index / 4;
            printf("pixel %zu, %zu differs\n", pixel % (size_t)width, pixel / (size_t)width);
            return 1;
        }
    }
    WebPFree(expected);
    WebPFree(actual);
    printf("identical\n");
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "-version") == 0) {
        int version = WebPGetEncoderVersion();
        printf("%d.%d.%d\n", version >> 16, (version >> 8) & 0xFF, version & 0xFF);
        return 0;
    }
    if ((argc == 5 || argc == 6) && strcmp(argv[1], "-encode") == 0) {
        return encode(atoi(argv[2]), atoi(argv[3]), argv[4], argc == 6 ? argv[5] : NULL);
    }
    if (argc == 4 && strcmp(argv[1], "-verify") == 0) {
        return verify(argv[2], argv[3]);
    }
    fprintf(stderr,
            "usage: lossless-oracle -encode <level> <runs> <source.pam> [<output.webp>]\n"
            "       lossless-oracle -verify <source.webp> <candidate.webp>\n"
            "       lossless-oracle -version\n");
    return 2;
}
