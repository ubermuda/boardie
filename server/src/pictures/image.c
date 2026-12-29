/* The library for JPEG leaves a function that failed with longjmp, which Zig can't do. So what uses it
 * is in C, and so is the little that uses the one for WebP. */
#include <setjmp.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <jpeglib.h>
#include <jerror.h>
#include <webp/decode.h>

struct trouble {
    struct jpeg_error_mgr about;
    jmp_buf back;
};

static void leave(j_common_ptr c) { longjmp(((struct trouble *)c->err)->back, 1); }

/* Without this, it prints what is odd about a file. */
static void say_nothing(j_common_ptr c, int level) { (void)c, (void)level; }

/* A file that ends too early has no preview. */
static void only_whole(j_common_ptr c, int level) {
    if (level < 0 && (c->err->msg_code == JWRN_JPEG_EOF || c->err->msg_code == JWRN_HIT_MARKER)) leave(c);
}

struct reader {
    void *context;
    /* Says how large the image is: its size as given, and the size that the rows have. */
    int (*start)(void *context, int width, int height, int wide, int high, int channels, int inverted);
    void (*row)(void *context, const unsigned char *pixels);
    /* A piece of what else is in the file. */
    void (*extra)(void *context, int marker, const unsigned char *bytes, unsigned length);
};

/* Reads an image row by row. Nothing larger than a few rows is kept, except for a progressive one. The
 * library makes it smaller while it reads, but never smaller than the size that is needed. */
int boardie_read_jpeg(const unsigned char *bytes, size_t length, int needed, long most_memory, const struct reader *to) {
    struct jpeg_decompress_struct c;
    struct trouble t;
    c.err = jpeg_std_error(&t.about);
    t.about.error_exit = leave;
    t.about.emit_message = only_whole;
    if (setjmp(t.back)) {
        jpeg_destroy_decompress(&c);
        return 0;
    }
    jpeg_create_decompress(&c);
    c.mem->max_memory_to_use = most_memory;
    jpeg_mem_src(&c, bytes, length);
    jpeg_save_markers(&c, JPEG_APP0 + 1, 0xffff);
    jpeg_save_markers(&c, JPEG_APP0 + 2, 0xffff);
    jpeg_read_header(&c, TRUE);
    for (jpeg_saved_marker_ptr m = c.marker_list; m; m = m->next) to->extra(to->context, m->marker - JPEG_APP0, m->data, m->data_length);
    int four = c.jpeg_color_space == JCS_CMYK || c.jpeg_color_space == JCS_YCCK;
    c.out_color_space = four ? JCS_CMYK : JCS_RGB;
    unsigned long long side = c.image_width > c.image_height ? c.image_width : c.image_height;
    c.scale_denom = 8;
    for (c.scale_num = 1; c.scale_num < 8 && side * c.scale_num < (unsigned long long)needed * 8; c.scale_num++) {}
    jpeg_calc_output_dimensions(&c);
    if (!to->start(to->context, c.image_width, c.image_height, c.output_width, c.output_height, c.out_color_components, four && c.saw_Adobe_marker)) leave((j_common_ptr)&c);
    jpeg_start_decompress(&c);
    JSAMPARRAY row = c.mem->alloc_sarray((j_common_ptr)&c, JPOOL_IMAGE, c.output_width * c.output_components, 1);
    while (c.output_scanline < c.output_height) {
        jpeg_read_scanlines(&c, row, 1);
        to->row(to->context, row[0]);
    }
    jpeg_destroy_decompress(&c);
    return 1;
}

/* Writes an image with three bytes for each pixel. The answer is freed with free(). */
int boardie_write_jpeg(const unsigned char *pixels, int width, int height, int quality, unsigned char **out, unsigned long *length) {
    struct jpeg_compress_struct c;
    struct trouble t;
    c.err = jpeg_std_error(&t.about);
    t.about.error_exit = leave;
    t.about.emit_message = say_nothing;
    *out = NULL;
    *length = 0;
    if (setjmp(t.back)) {
        jpeg_destroy_compress(&c);
        free(*out);
        return 0;
    }
    jpeg_create_compress(&c);
    jpeg_mem_dest(&c, out, length);
    c.image_width = width;
    c.image_height = height;
    c.input_components = 3;
    c.in_color_space = JCS_RGB;
    jpeg_set_defaults(&c);
    jpeg_set_quality(&c, quality, TRUE);
    jpeg_start_compress(&c, TRUE);
    while (c.next_scanline < c.image_height) {
        JSAMPROW row = (JSAMPROW)(pixels + (size_t)c.next_scanline * width * 3);
        jpeg_write_scanlines(&c, &row, 1);
    }
    jpeg_finish_compress(&c);
    jpeg_destroy_compress(&c);
    return 1;
}

/* Says how large an image is, and whether all of its pixels are kept while it is read. */
int boardie_webp_size(const unsigned char *bytes, size_t length, int *width, int *height, int *lossless) {
    WebPBitstreamFeatures f;
    if (WebPGetFeatures(bytes, length, &f) != VP8_STATUS_OK || f.has_animation) return 0;
    *width = f.width;
    *height = f.height;
    *lossless = f.format != 1;
    return 1;
}

/* Reads an image at a smaller size, with four bytes for each pixel. */
int boardie_read_webp(const unsigned char *bytes, size_t length, int width, int height, unsigned char *out) {
    WebPDecoderConfig c;
    if (!WebPInitDecoderConfig(&c)) return 0;
    c.options.use_scaling = 1;
    c.options.scaled_width = width;
    c.options.scaled_height = height;
    c.output.colorspace = MODE_RGBA;
    c.output.is_external_memory = 1;
    c.output.u.RGBA.rgba = out;
    c.output.u.RGBA.stride = width * 4;
    c.output.u.RGBA.size = (size_t)width * height * 4;
    return WebPDecode(bytes, length, &c) == VP8_STATUS_OK;
}
