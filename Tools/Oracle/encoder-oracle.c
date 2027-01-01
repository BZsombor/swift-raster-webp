// Measures libwebp's encoders and checks files with libwebp's decoder, as the reference for the
// encoder. It is a test oracle and is never part of the package.
//
// usage: encoder-oracle -encode <level> <runs> <source.pam> [<output.webp>]
//        encoder-oracle -animate <default|smallest> <runs> <frame.pam>...
//        encoder-oracle -encode-lossy <method> <quality> <runs> <source.pam> [<output.webp>]
//        encoder-oracle -quality <source.pam> <candidate.webp>
//        encoder-oracle -verify <source.webp> <candidate.webp>
//        encoder-oracle -version
//
// The source of the encode mode is a PAM file with four channels. Reading it needs no decoder,
// so a decoder's memory cannot hide the encoder's. The other sources are lossless WebP files.
//
// The encode mode encodes the RGBA pixels with `WebPConfigLosslessPreset(level)`, on one
// thread and with `exact`, so every pixel is kept. It prints the file size in bytes, the
// shortest encoding time in milliseconds, and the peak growth of the heap during the first
// encoding in bytes. Both measurements start from the RGBA pixels, so they include libwebp's
// copy of them, as they include the Swift encoder's.
//
// The animate mode does the same for an animation whose frames last 40 milliseconds each, with
// `WebPAnimEncoder` and the settings of `img2webp -lossless -exact`, or `-min_size` with them.
//
// The encode-lossy mode does the same for a lossy file with the default settings at a method and
// a quality.
//
// The quality mode decodes a file with libwebp and prints how close it is to the source: the
// PSNR of the RGB channels, the PSNR of the luma, and the structural similarity of the luma
// (SSIM) as `-10 log10(1 - SSIM)`, all in decibels. The SSIM is the average over 8x8 windows,
// which start every 4 pixels. The alpha channel must be identical, or the mode fails.
//
// The verify mode decodes both files with libwebp and exits with 0 when their RGBA pixels are
// identical, including the color of transparent pixels.
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <malloc/malloc.h>
#else
#include <malloc.h>
#endif
#include <webp/decode.h>
#include <webp/encode.h>
#include <webp/mux.h>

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

// The bytes that the heap holds now.
static long long heap_in_use(void) {
#ifdef __APPLE__
    malloc_statistics_t statistics;
    malloc_zone_statistics(NULL, &statistics);
    return (long long)statistics.size_in_use;
#else
    struct mallinfo2 info = mallinfo2();
    return (long long)(info.uordblks + info.hblkhd);
#endif
}

// Samples the heap every 100 microseconds and keeps the largest value. Resident memory would
// also count memory that the allocator keeps after it is freed, such as the input file's.
static volatile int sampling;
static volatile long long heap_peak;

static void *sample_heap(void *unused) {
    (void)unused;
    while (sampling) {
        long long value = heap_in_use();
        if (value > heap_peak) heap_peak = value;
        usleep(100);
    }
    return NULL;
}

// Starts sampling and returns the bytes that the heap holds now, or -1 without a thread.
static long long start_sampling(pthread_t *sampler) {
    long long before = heap_in_use();
    heap_peak = before;
    sampling = 1;
    return pthread_create(sampler, NULL, sample_heap, NULL) == 0 ? before : -1;
}

// Stops sampling and returns the peak growth of the heap.
static long long stop_sampling(pthread_t sampler, long long before) {
    sampling = 0;
    pthread_join(sampler, NULL);
    long long after = heap_in_use();
    return (heap_peak > after ? heap_peak : after) - before;
}

// Encodes without loss at `level`, or with loss at `method` and `quality` if `level` is negative.
static int encode(int level, int method, float quality, int runs, const char *source, const char *output) {
    int width, height;
    uint8_t *pixels = read_pam(source, &width, &height);
    if (!pixels) return 1;

    double best = 1e300;
    size_t size = 0;
    long long growth = 0;
    for (int run = 0; run < runs; run++) {
        WebPConfig config;
        if (!WebPConfigInit(&config)) return 1;
        if (level >= 0) {
            if (!WebPConfigLosslessPreset(&config, level)) return 1;
            config.exact = 1;
        } else {
            config.method = method;
            config.quality = quality;
        }
        config.thread_level = 0;

        WebPMemoryWriter writer;
        WebPMemoryWriterInit(&writer);

        pthread_t sampler;
        long long before = run == 0 ? start_sampling(&sampler) : 0;
        if (before < 0) return 1;
        double start = now_ms();
        WebPPicture picture;
        if (!WebPPictureInit(&picture)) return 1;
        picture.use_argb = level >= 0;
        picture.width = width;
        picture.height = height;
        if (!WebPPictureImportRGBA(&picture, pixels, width * 4)) return 1;
        picture.writer = WebPMemoryWrite;
        picture.custom_ptr = &writer;
        if (!WebPEncode(&config, &picture)) return 1;
        double elapsed = now_ms() - start;
        if (run == 0) growth = stop_sampling(sampler, before);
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

// Encodes frames without loss, or with loss if the quality is not negative.
static int animate(int smallest, float quality, int runs, const char *output, int count, char **sources) {
    int width = 0, height = 0;
    uint8_t **frames = calloc((size_t)count, sizeof *frames);
    for (int index = 0; index < count; index++) {
        frames[index] = read_pam(sources[index], &width, &height);
        if (!frames[index]) return 1;
    }

    double best = 1e300;
    size_t size = 0;
    long long growth = 0;
    for (int run = 0; run < runs; run++) {
        pthread_t sampler;
        long long before = run == 0 ? start_sampling(&sampler) : 0;
        if (before < 0) return 1;
        double start = now_ms();

        WebPConfig config;
        WebPAnimEncoderOptions options;
        if (!WebPConfigInit(&config) || !WebPAnimEncoderOptionsInit(&options)) return 1;
        config.lossless = quality < 0;
        config.exact = quality < 0;
        if (quality >= 0) config.quality = quality;
        options.minimize_size = smallest;
        WebPAnimEncoder *encoder = WebPAnimEncoderNew(width, height, &options);
        if (!encoder) return 1;
        for (int index = 0; index < count; index++) {
            WebPPicture picture;
            if (!WebPPictureInit(&picture)) return 1;
            picture.use_argb = 1;
            picture.width = width;
            picture.height = height;
            if (!WebPPictureImportRGBA(&picture, frames[index], width * 4)) return 1;
            if (!WebPAnimEncoderAdd(encoder, &picture, index * 40, &config)) return 1;
            WebPPictureFree(&picture);
        }
        WebPData file;
        WebPDataInit(&file);
        if (!WebPAnimEncoderAdd(encoder, NULL, count * 40, NULL)) return 1;
        if (!WebPAnimEncoderAssemble(encoder, &file)) return 1;
        WebPAnimEncoderDelete(encoder);

        double elapsed = now_ms() - start;
        if (run == 0) growth = stop_sampling(sampler, before);
        if (elapsed < best) best = elapsed;
        size = file.size;
        if (output && run == 0) {
            FILE *stream = fopen(output, "wb");
            if (!stream || fwrite(file.bytes, 1, file.size, stream) != file.size || fclose(stream) != 0) return 1;
        }
        WebPDataClear(&file);
    }

    printf("%zu\t%.3f\t%lld\n", size, best, growth);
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

static double *luma(const uint8_t *pixels, size_t count) {
    double *result = malloc(count * sizeof *result);
    for (size_t index = 0; index < count; index++) {
        const uint8_t *pixel = pixels + 4 * index;
        result[index] = 0.299 * pixel[0] + 0.587 * pixel[1] + 0.114 * pixel[2];
    }
    return result;
}

static double decibels(double error) {
    return error > 1e-10 ? -10 * log10(error) : 100;
}

// The structural similarity of two 8x8 windows.
static double similarity(const double *a, const double *b, size_t stride) {
    double sum_a = 0, sum_b = 0, sum_aa = 0, sum_bb = 0, sum_ab = 0;
    for (int row = 0; row < 8; row++) {
        for (int column = 0; column < 8; column++) {
            double x = a[row * stride + column], y = b[row * stride + column];
            sum_a += x;
            sum_b += y;
            sum_aa += x * x;
            sum_bb += y * y;
            sum_ab += x * y;
        }
    }
    double mean_a = sum_a / 64, mean_b = sum_b / 64;
    double variance_a = sum_aa / 64 - mean_a * mean_a, variance_b = sum_bb / 64 - mean_b * mean_b;
    double covariance = sum_ab / 64 - mean_a * mean_b;
    double c1 = 0.01 * 255 * 0.01 * 255, c2 = 0.03 * 255 * 0.03 * 255;
    return (2 * mean_a * mean_b + c1) * (2 * covariance + c2) /
           ((mean_a * mean_a + mean_b * mean_b + c1) * (variance_a + variance_b + c2));
}

static int compare_quality(const char *source, const char *candidate) {
    int width, height, candidate_width, candidate_height;
    uint8_t *expected = read_pam(source, &width, &height);
    uint8_t *actual = decode_rgba(candidate, &candidate_width, &candidate_height);
    if (!expected || !actual || width != candidate_width || height != candidate_height) {
        printf("libwebp cannot decode %s to the size of the source\n", candidate);
        return 1;
    }
    size_t count = (size_t)width * height;
    double rgb_error = 0;
    for (size_t index = 0; index < 4 * count; index++) {
        double difference = (double)expected[index] - actual[index];
        if (index % 4 == 3) {
            if (difference != 0) {
                printf("the alpha of pixel %zu differs\n", index / 4);
                return 1;
            }
        } else if (expected[index | 3] > 0) {
            // Fully transparent pixels may have any color.
            rgb_error += difference * difference;
        } else {
            expected[index] = actual[index];
        }
    }

    double *a = luma(expected, count), *b = luma(actual, count);
    double luma_error = 0;
    for (size_t index = 0; index < count; index++) luma_error += (a[index] - b[index]) * (a[index] - b[index]);
    double total = 0;
    size_t windows = 0;
    for (int y = 0; y + 8 <= height; y += 4) {
        for (int x = 0; x + 8 <= width; x += 4) {
            size_t start = (size_t)y * width + x;
            total += similarity(a + start, b + start, (size_t)width);
            windows++;
        }
    }
    printf("%.4f\t%.4f\t%.4f\n", decibels(rgb_error / (3.0 * count) / 65025), decibels(luma_error / count / 65025),
           decibels(1 - total / (windows ? windows : 1)));
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "-version") == 0) {
        int version = WebPGetEncoderVersion();
        printf("%d.%d.%d\n", version >> 16, (version >> 8) & 0xFF, version & 0xFF);
        return 0;
    }
    if ((argc == 5 || argc == 6) && strcmp(argv[1], "-encode") == 0) {
        return encode(atoi(argv[2]), 0, 0, atoi(argv[3]), argv[4], argc == 6 ? argv[5] : NULL);
    }
    if ((argc == 6 || argc == 7) && strcmp(argv[1], "-encode-lossy") == 0) {
        float quality = (float)atof(argv[3]);
        return encode(-1, atoi(argv[2]), quality, atoi(argv[4]), argv[5], argc == 7 ? argv[6] : NULL);
    }
    if (argc == 4 && strcmp(argv[1], "-quality") == 0) {
        return compare_quality(argv[2], argv[3]);
    }
    if (argc >= 5 && strcmp(argv[1], "-animate") == 0) {
        return animate(strcmp(argv[2], "smallest") == 0, -1, atoi(argv[3]), NULL, argc - 4, argv + 4);
    }
    if (argc >= 6 && strcmp(argv[1], "-animate-lossy") == 0) {
        return animate(0, (float)atof(argv[2]), atoi(argv[3]), argv[4], argc - 5, argv + 5);
    }
    if (argc == 4 && strcmp(argv[1], "-verify") == 0) {
        return verify(argv[2], argv[3]);
    }
    fprintf(stderr,
            "usage: encoder-oracle -encode <level> <runs> <source.pam> [<output.webp>]\n"
            "       encoder-oracle -animate <default|smallest> <runs> <frame.pam>...\n"
            "       encoder-oracle -animate-lossy <quality> <runs> <output.webp> <frame.pam>...\n"
            "       encoder-oracle -encode-lossy <method> <quality> <runs> <source.pam> [<output.webp>]\n"
            "       encoder-oracle -quality <source.pam> <candidate.webp>\n"
            "       encoder-oracle -verify <source.webp> <candidate.webp>\n"
            "       encoder-oracle -version\n");
    return 2;
}
