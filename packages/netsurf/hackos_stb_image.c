/*
 * HackOS 95 - NetSurf 3.11 PNG/JPEG Content Handler via upstream stb_image.h
 */
#include "hackos_netsurf.h"
#include "netsurf/content.h"
#include "content/llcache.h"
#include "content/content_protected.h"
#include "content/content_factory.h"
#include "desktop/gui_internal.h"
#include "desktop/bitmap.h"
#include "image/image.h"

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_PNG
#define STBI_ONLY_JPEG
#define STBI_NO_STDIO
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STBI_NO_THREAD_LOCALS
#define STBI_NO_SIMD
#include "stb_image.h"

#include <stdlib.h>
#include <string.h>

typedef struct {
    struct content base;
    struct bitmap *bitmap;
} HackStbContent;

static nserror hstb_create(const struct content_handler *handler,
                           lwc_string *imime_type,
                           const struct http_parameter *params,
                           llcache_handle *llcache,
                           const char *fallback_charset,
                           bool quirks,
                           struct content **c) {
    HackStbContent *sc = (HackStbContent *)calloc(1, sizeof(*sc));
    if (!sc) return NSERROR_NOMEM;
    nserror err = content__init(&sc->base, handler, imime_type, params,
                                llcache, fallback_charset, quirks);
    if (err != NSERROR_OK) {
        free(sc);
        return err;
    }
    *c = (struct content *)sc;
    return NSERROR_OK;
}

static bool hstb_convert(struct content *c) {
    HackStbContent *sc = (HackStbContent *)c;
    size_t src_len = 0;
    const uint8_t *src = content__get_source_data(c, &src_len);
    if (!src || src_len == 0) {
        content_broadcast_error(c, NSERROR_INVALID, NULL);
        return false;
    }

    int w = 0, h = 0, comp = 0;
    unsigned char *rgba = stbi_load_from_memory(src, (int)src_len, &w, &h, &comp, 4);
    if (!rgba || w <= 0 || h <= 0) {
        if (rgba) stbi_image_free(rgba);
        content_broadcast_error(c, NSERROR_INVALID, NULL);
        return false;
    }

    void *bm = guit->bitmap->create(w, h, BITMAP_NONE);
    if (!bm) {
        stbi_image_free(rgba);
        content_broadcast_error(c, NSERROR_NOMEM, NULL);
        return false;
    }

    uint32_t *dst = (uint32_t *)guit->bitmap->get_buffer(bm);
    bool opaque = true;
    size_t npix = (size_t)w * (size_t)h;
    for (size_t i = 0; i < npix; i++) {
        uint8_t r = rgba[i * 4 + 0];
        uint8_t g = rgba[i * 4 + 1];
        uint8_t b = rgba[i * 4 + 2];
        uint8_t a = rgba[i * 4 + 3];
        if (a < 255) opaque = false;
        /* HackOS ARGB32 (little-endian BITMAP_LAYOUT_B8G8R8A8) */
        dst[i] = ((uint32_t)a << 24) | ((uint32_t)r << 16) | ((uint32_t)g << 8) | (uint32_t)b;
    }
    stbi_image_free(rgba);

    guit->bitmap->set_opaque(bm, opaque);
    guit->bitmap->modified(bm);

    sc->bitmap = (struct bitmap *)bm;
    c->width = w;
    c->height = h;
    c->size += (unsigned long)(npix * 4u);

    content_set_ready(c);
    content_set_done(c);
    content_set_status(c, "");
    return true;
}

static void hstb_destroy(struct content *c) {
    HackStbContent *sc = (HackStbContent *)c;
    if (sc->bitmap) {
        guit->bitmap->destroy(sc->bitmap);
        sc->bitmap = NULL;
    }
}

static bool hstb_redraw(struct content *c, struct content_redraw_data *data,
                        const struct rect *clip, const struct redraw_context *ctx) {
    HackStbContent *sc = (HackStbContent *)c;
    if (!sc->bitmap) return false;
    return image_bitmap_plot(sc->bitmap, data, clip, ctx);
}

static nserror hstb_clone(const struct content *old, struct content **newc) {
    HackStbContent *nc = (HackStbContent *)calloc(1, sizeof(*nc));
    if (!nc) return NSERROR_NOMEM;
    nserror err = content__clone(old, &nc->base);
    if (err != NSERROR_OK) {
        content_destroy(&nc->base);
        return err;
    }
    if (old->status == CONTENT_STATUS_READY || old->status == CONTENT_STATUS_DONE) {
        if (!hstb_convert(&nc->base)) {
            content_destroy(&nc->base);
            return NSERROR_CLONE_FAILED;
        }
    }
    *newc = (struct content *)nc;
    return NSERROR_OK;
}

static void *hstb_get_internal(const struct content *c, void *context) {
    (void)context;
    const HackStbContent *sc = (const HackStbContent *)c;
    return sc->bitmap;
}

static content_type hstb_type(void) {
    return CONTENT_IMAGE;
}

static bool hstb_is_opaque(struct content *c) {
    HackStbContent *sc = (HackStbContent *)c;
    return sc->bitmap ? guit->bitmap->get_opaque(sc->bitmap) : false;
}

static const struct content_handler hstb_handler = {
    .create        = hstb_create,
    .data_complete = hstb_convert,
    .destroy       = hstb_destroy,
    .redraw        = hstb_redraw,
    .clone         = hstb_clone,
    .get_internal  = hstb_get_internal,
    .type          = hstb_type,
    .is_opaque     = hstb_is_opaque,
    .no_share      = false,
};

nserror hackos_stb_image_register(void) {
    static const char *types[] = {
        "image/png",
        "image/x-png",
        "image/jpeg",
        "image/jpg",
        "image/pjpeg",
    };
    for (size_t i = 0; i < sizeof(types) / sizeof(types[0]); i++) {
        nserror err = content_factory_register_handler(types[i], &hstb_handler);
        if (err != NSERROR_OK) return err;
    }
    return NSERROR_OK;
}

uint8_t *hackos_inflate_gzip(const uint8_t *src, size_t src_len, size_t *out_len) {
    if (!src || src_len < 18 || !out_len) return NULL;
    if (src[0] != 0x1Fu || src[1] != 0x8Bu || src[2] != 0x08u) return NULL;

    uint8_t flg = src[3];
    size_t off = 10u;
    size_t end = src_len - 8u; /* strip 4B CRC32 + 4B ISIZE trailer */

    if (flg & 0x04u) { /* FEXTRA */
        if (off + 2u > end) return NULL;
        uint16_t xlen = (uint16_t)src[off] | ((uint16_t)src[off + 1u] << 8);
        off += 2u + (size_t)xlen;
    }
    if (flg & 0x08u) { /* FNAME */
        while (off < end && src[off] != 0) off++;
        if (off >= end) return NULL;
        off++;
    }
    if (flg & 0x10u) { /* FCOMMENT */
        while (off < end && src[off] != 0) off++;
        if (off >= end) return NULL;
        off++;
    }
    if (flg & 0x02u) { /* FHCRC */
        off += 2u;
    }
    if (off >= end) return NULL;

    uint32_t isize = (uint32_t)src[src_len - 4u] |
                     ((uint32_t)src[src_len - 3u] << 8) |
                     ((uint32_t)src[src_len - 2u] << 16) |
                     ((uint32_t)src[src_len - 1u] << 24);
    int guess = (int)isize;
    if (guess < 4096) guess = 4096;
    if (guess > 4 * 1024 * 1024) guess = 4 * 1024 * 1024;

    int olen = 0;
    char *dec = stbi_zlib_decode_malloc_guesssize_headerflag(
        (const char *)(src + off), (int)(end - off), guess, &olen, 0);
    if (!dec || olen < 0) {
        if (dec) free(dec);
        return NULL;
    }
    *out_len = (size_t)olen;
    return (uint8_t *)dec;
}

uint8_t *hackos_inflate_deflate(const uint8_t *src, size_t src_len, size_t *out_len) {
    if (!src || src_len < 2 || !out_len) return NULL;
    int guess = (int)(src_len * 4u);
    if (guess < 4096) guess = 4096;
    if (guess > 4 * 1024 * 1024) guess = 4 * 1024 * 1024;

    int olen = 0;
    /* Try zlib-wrapped deflate (RFC 1950) first */
    char *dec = stbi_zlib_decode_malloc_guesssize_headerflag(
        (const char *)src, (int)src_len, guess, &olen, 1);
    if (!dec || olen < 0) {
        if (dec) free(dec);
        /* Fallback to raw deflate (RFC 1951) */
        olen = 0;
        dec = stbi_zlib_decode_malloc_guesssize_headerflag(
            (const char *)src, (int)src_len, guess, &olen, 0);
    }
    if (!dec || olen < 0) {
        if (dec) free(dec);
        return NULL;
    }
    *out_len = (size_t)olen;
    return (uint8_t *)dec;
}
