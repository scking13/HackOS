/*
 * HackOS 95 - NetSurf 3.11 HTTP/HTTPS Fetcher backed by HackABI v2
 *
 * Uses g_os->http_request(&req, &resp) (full GET/POST/HEAD, HTTP + TLS 1.3
 * HTTPS, custom headers, response headers, redirects, shared OS progress bar)
 * with fallback to g_os->http_get() on v1 hosts.
 */
#include "hackos_netsurf.h"
#include "utils/corestrings.h"
#include "utils/ring.h"
#include "content/fetch.h"
#include "content/fetchers.h"

#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define NS_HTTP_BODY_CAP   (1u * 1024u * 1024u)
#define NS_HTTP_HDR_CAP    16384u
#define NS_DATA_CHUNK      65536u

struct hackos_fetch_ctx {
    struct fetch *parent;
    nsurl *url;
    char  *method;
    char  *req_headers;
    char  *req_body;
    uint32_t req_body_len;
    bool   aborted;
    bool   locked;
    int    async_id;
    struct hackos_fetch_ctx *r_next;
    struct hackos_fetch_ctx *r_prev;
};

static struct hackos_fetch_ctx *g_http_ring = NULL;
static int g_async_inflight = 0;
static bool g_hhf_polling = false;
static uint8_t *g_poll_body = NULL;
static char    *g_poll_hdrs = NULL;

static bool hhf_init(lwc_string *scheme) {
    (void)scheme;
    return true;
}

static void hhf_fini(lwc_string *scheme) {
    (void)scheme;
}

static bool hhf_acceptable(const nsurl *url) {
    (void)url;
    return true;
}

static void _send_cb(struct hackos_fetch_ctx *c, const fetch_msg *msg) {
    c->locked = true;
    fetch_send_callback(msg, c->parent);
    c->locked = false;
}

static void _send_hdr_line(struct hackos_fetch_ctx *c, const char *line, size_t len) {
    if (!line || len == 0 || c->aborted) return;
    fetch_msg msg;
    msg.type = FETCH_HEADER;
    msg.data.header_or_data.buf = (const uint8_t *)line;
    msg.data.header_or_data.len = len;
    _send_cb(c, &msg);
}

static bool _should_skip_req_hdr(const char *h) {
    if (!h) return true;
    return (strncasecmp(h, "Host:", 5) == 0) ||
           (strncasecmp(h, "Connection:", 11) == 0) ||
           (strncasecmp(h, "Accept-Encoding:", 16) == 0) ||
           (strncasecmp(h, "Content-Length:", 15) == 0);
}

static bool _hdr_value_contains_ci(const char *hdrs, uint32_t hdr_len,
                                   const char *prefix, const char *needle) {
    if (!hdrs || hdr_len == 0) return false;
    size_t plen = strlen(prefix);
    size_t nlen = strlen(needle);
    const char *p = hdrs;
    const char *end = hdrs + hdr_len;
    while (p < end) {
        const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
        size_t llen = nl ? (size_t)(nl - p) : (size_t)(end - p);
        if (llen >= plen && strncasecmp(p, prefix, plen) == 0) {
            for (size_t i = plen; i + nlen <= llen; i++) {
                if (strncasecmp(p + i, needle, nlen) == 0) return true;
            }
        }
        if (!nl) break;
        p = nl + 1;
    }
    return false;
}

static const char *_sniff_content_type(const uint8_t *body, uint32_t body_len, const char *url_str) {
    if (body && body_len >= 8 &&
        body[0] == 0x89 && body[1] == 'P' && body[2] == 'N' && body[3] == 'G' &&
        body[4] == 0x0D && body[5] == 0x0A && body[6] == 0x1A && body[7] == 0x0A) {
        return "image/png";
    }
    if (body && body_len >= 3 && body[0] == 0xFF && body[1] == 0xD8 && body[2] == 0xFF) {
        return "image/jpeg";
    }
    if (body && body_len >= 4 && memcmp(body, "GIF8", 4) == 0) {
        return "image/gif";
    }
    if (body && body_len >= 2 && body[0] == 'B' && body[1] == 'M') {
        return "image/bmp";
    }
    if (body && body_len >= 4 &&
        body[0] == 0x00 && body[1] == 0x00 && body[2] == 0x01 && body[3] == 0x00) {
        return "image/x-icon";
    }
    if (url_str) {
        const char *q = strchr(url_str, '?');
        const char *f = strchr(url_str, '#');
        const char *end = url_str + strlen(url_str);
        if (q && q < end) end = q;
        if (f && f < end) end = f;
        size_t plen = (size_t)(end - url_str);
        if (plen >= 4 && strncasecmp(end - 4, ".css", 4) == 0) return "text/css";
        if (plen >= 3 && strncasecmp(end - 3, ".js", 3) == 0) return "application/javascript";
        if (plen >= 4 && strncasecmp(end - 4, ".txt", 4) == 0) return "text/plain";
        if (plen >= 5 && strncasecmp(end - 5, ".json", 5) == 0) return "application/json";
        if (plen >= 4 && strncasecmp(end - 4, ".svg", 4) == 0) return "image/svg+xml";
        if (plen >= 4 && strncasecmp(end - 4, ".png", 4) == 0) return "image/png";
        if (plen >= 4 && strncasecmp(end - 4, ".jpg", 4) == 0) return "image/jpeg";
        if (plen >= 5 && strncasecmp(end - 5, ".jpeg", 5) == 0) return "image/jpeg";
        if (plen >= 4 && strncasecmp(end - 4, ".gif", 4) == 0) return "image/gif";
        if (plen >= 4 && strncasecmp(end - 4, ".bmp", 4) == 0) return "image/bmp";
        if (plen >= 4 && strncasecmp(end - 4, ".ico", 4) == 0) return "image/x-icon";
    }
    return "text/html";
}

static bool _extract_html_redirect_href(const uint8_t *body, uint32_t body_len,
                                        char *out, size_t out_cap) {
    if (!body || body_len == 0 || !out || out_cap < 8) return false;
    for (uint32_t i = 0; i + 7 < body_len; i++) {
        if (strncasecmp((const char *)(body + i), "href=", 5) != 0) continue;
        char quote = (char)body[i + 5];
        if (quote != '"' && quote != '\'') continue;
        uint32_t s = i + 6;
        uint32_t e = s;
        while (e < body_len && (char)body[e] != quote && (e - s) < out_cap - 1) e++;
        if (e <= s || e >= body_len) continue;
        size_t len = (size_t)(e - s);
        const char *u = (const char *)(body + s);
        if ((len >= 7 && strncasecmp(u, "http://", 7) == 0) ||
            (len >= 8 && strncasecmp(u, "https://", 8) == 0) ||
            (len >= 1 && u[0] == '/')) {
            memcpy(out, u, len);
            out[len] = '\0';
            return true;
        }
    }
    return false;
}

static void *hhf_setup(struct fetch *parent_fetch, nsurl *url,
                       bool only_2xx, bool downgrade_tls,
                       const char *post_urlenc,
                       const struct fetch_multipart_data *post_multipart,
                       const char **headers) {
    (void)only_2xx;
    (void)downgrade_tls;
    (void)post_multipart;

    struct hackos_fetch_ctx *c = (struct hackos_fetch_ctx *)calloc(1, sizeof(*c));
    if (!c) return NULL;
    c->parent = parent_fetch;
    c->url = nsurl_ref(url);
    c->async_id = -1;
    c->method = strdup(post_urlenc ? "POST" : "GET");
    if (post_urlenc) {
        c->req_body = strdup(post_urlenc);
        c->req_body_len = (uint32_t)strlen(post_urlenc);
    }

    /* Flatten optional NetSurf request headers into "Key: Val\r\n" */
    size_t hlen = 0;
    if (post_urlenc) hlen += 64;
    if (headers) {
        for (size_t i = 0; headers[i]; i++) {
            if (_should_skip_req_hdr(headers[i])) continue;
            hlen += strlen(headers[i]) + 2;
        }
    }
    if (hlen > 0) {
        c->req_headers = (char *)malloc(hlen + 1);
        if (c->req_headers) {
            c->req_headers[0] = '\0';
            if (post_urlenc) {
                strcat(c->req_headers, "Content-Type: application/x-www-form-urlencoded\r\n");
            }
            if (headers) {
                for (size_t i = 0; headers[i]; i++) {
                    if (_should_skip_req_hdr(headers[i])) continue;
                    strcat(c->req_headers, headers[i]);
                    strcat(c->req_headers, "\r\n");
                }
            }
        }
    }

    RING_INSERT(g_http_ring, c);
    return c;
}

static bool hhf_start(void *ctx) {
    struct hackos_fetch_ctx *c = (struct hackos_fetch_ctx *)ctx;
    if (!c || c->aborted) return true;
    /* Non-blocking submit on HackABI v3 hosts */
    if (g_os && g_os->count >= 63u && g_os->http_async_start && g_os->http_async_poll) {
        HackHttpReq req;
        memset(&req, 0, sizeof(req));
        req.method = c->method;
        req.url = nsurl_access(c->url);
        req.req_headers = c->req_headers;
        req.req_body = c->req_body;
        req.req_body_len = c->req_body_len;
        req.flags = HTTP_F_NO_REDIRECT | HTTP_F_NO_PROGRESS;
        int jid = g_os->http_async_start(&req);
        if (jid >= 0) {
            c->async_id = jid;
            g_async_inflight++;
        }
    }
    return true;
}

static void _async_done_progress(void) {
    if (g_async_inflight > 0) {
        g_async_inflight--;
    }
}

static void hhf_abort(void *ctx) {
    struct hackos_fetch_ctx *c = (struct hackos_fetch_ctx *)ctx;
    if (!c) return;
    c->aborted = true;
    if (c->async_id >= 0 && g_os && g_os->count >= 63u && g_os->http_async_cancel) {
        g_os->http_async_cancel(c->async_id);
        c->async_id = -1;
        _async_done_progress();
    }
}

static void hhf_free(void *ctx) {
    struct hackos_fetch_ctx *c = (struct hackos_fetch_ctx *)ctx;
    if (!c) return;
    if (c->async_id >= 0 && g_os && g_os->count >= 63u && g_os->http_async_cancel) {
        g_os->http_async_cancel(c->async_id);
        c->async_id = -1;
        _async_done_progress();
    }
    if (c->url) nsurl_unref(c->url);
    free(c->method);
    free(c->req_headers);
    free(c->req_body);
    free(c);
}

static bool _has_header_prefix(const char *hdrs, uint32_t hdr_len, const char *prefix) {
    if (!hdrs || hdr_len == 0) return false;
    size_t plen = strlen(prefix);
    const char *p = hdrs;
    const char *end = hdrs + hdr_len;
    while (p < end) {
        const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
        size_t llen = nl ? (size_t)(nl - p) : (size_t)(end - p);
        if (llen >= plen && strncasecmp(p, prefix, plen) == 0) return true;
        if (!nl) break;
        p = nl + 1;
    }
    return false;
}

static void _process_one(struct hackos_fetch_ctx *c) {
    const char *url_str = nsurl_access(c->url);
    uint8_t *body = (uint8_t *)malloc(NS_HTTP_BODY_CAP);
    if (!body) {
        fetch_msg m;
        m.type = FETCH_ERROR;
        m.data.error = "Out of memory allocating HTTP buffer";
        _send_cb(c, &m);
        return;
    }

    bool use_prog = (g_os && g_os->count >= 56u && g_os->progress_begin && g_os->progress_update && g_os->progress_end);
    if (use_prog) {
        g_os->progress_begin("NetSurf 3.11", url_str, 0);
    }

    int status = 0;
    uint32_t body_len = 0;
    char ctype[64];
    char location[256];
    ctype[0] = '\0';
    location[0] = '\0';
    char *resp_hdrs = NULL;
    uint32_t resp_hdrs_len = 0;
    int rc = -1;

    if (g_os && g_os->count >= 53u && g_os->http_request) {
        resp_hdrs = (char *)calloc(1, NS_HTTP_HDR_CAP);
        HackHttpReq req;
        HackHttpResp resp;
        memset(&req, 0, sizeof(req));
        memset(&resp, 0, sizeof(resp));
        req.method = c->method;
        req.url = url_str;
        req.req_headers = c->req_headers;
        req.req_body = c->req_body;
        req.req_body_len = c->req_body_len;
        req.flags = HTTP_F_NO_REDIRECT | HTTP_F_NO_PROGRESS;

        resp.body_buf = body;
        resp.body_cap = NS_HTTP_BODY_CAP;
        resp.resp_headers_buf = resp_hdrs;
        resp.resp_headers_cap = resp_hdrs ? NS_HTTP_HDR_CAP : 0;

        rc = g_os->http_request(&req, &resp);
        status = resp.status;
        body_len = resp.body_len;
        if (resp.content_type[0]) {
            strncpy(ctype, resp.content_type, sizeof(ctype) - 1);
            ctype[sizeof(ctype) - 1] = '\0';
        }
        if (resp.location[0]) {
            strncpy(location, resp.location, sizeof(location) - 1);
            location[sizeof(location) - 1] = '\0';
        }
        resp_hdrs_len = resp.resp_headers_len;
    } else if (g_os && g_os->http_get) {
        rc = g_os->http_get(url_str, body, NS_HTTP_BODY_CAP, &status);
        if (rc >= 0) body_len = (uint32_t)rc;
    }

    if (use_prog) {
        if (rc >= 0) g_os->progress_update(body_len, body_len ? body_len : 1u, "Loaded");
        g_os->progress_end();
    }

    if (rc < 0 && status == 0) {
        free(resp_hdrs);
        free(body);
        fetch_msg m;
        m.type = FETCH_ERROR;
        m.data.error = "HTTP request failed";
        _send_cb(c, &m);
        return;
    }

    /* Detect Content-Encoding: deflate before stripping encoding headers */
    bool has_deflate_hdr = _hdr_value_contains_ci(resp_hdrs, resp_hdrs_len, "Content-Encoding:", "deflate");

    /* Decompress gzip/deflate body defensively even on older kernels */
    if (body_len >= 18 && body[0] == 0x1Fu && body[1] == 0x8Bu && body[2] == 0x08u) {
        size_t inf_len = 0;
        uint8_t *inf = hackos_inflate_gzip(body, body_len, &inf_len);
        if (inf) {
            free(body);
            body = inf;
            body_len = (uint32_t)inf_len;
        }
    } else if (has_deflate_hdr && body_len >= 2) {
        size_t inf_len = 0;
        uint8_t *inf = hackos_inflate_deflate(body, body_len, &inf_len);
        if (inf) {
            free(body);
            body = inf;
            body_len = (uint32_t)inf_len;
        }
    }

    fetch_set_http_code(c->parent, status > 0 ? status : 200);

    /* Handle HTTP redirects cleanly (with HTML href fallback for unpatched kernels) */
    if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
        if (location[0] == '\0') {
            _extract_html_redirect_href(body, body_len, location, sizeof(location));
        }
        if (location[0] != '\0') {
            char lh[300];
            snprintf(lh, sizeof(lh), "Location: %s", location);
            _send_hdr_line(c, lh, strlen(lh));
            if (!c->aborted) {
                fetch_msg rm;
                rm.type = FETCH_REDIRECT;
                rm.data.redirect = location;
                _send_cb(c, &rm);
            }
            free(resp_hdrs);
            free(body);
            return;
        }
    }

    /* Emit status line and response headers (avoid duplicate HTTP/, Transfer-Encoding, Content-Encoding, Content-Length) */
    char sline[64];
    snprintf(sline, sizeof(sline), "HTTP/1.1 %d OK", status > 0 ? status : 200);
    _send_hdr_line(c, sline, strlen(sline));

    if (resp_hdrs && resp_hdrs_len > 0) {
        const char *p = resp_hdrs;
        const char *end = resp_hdrs + resp_hdrs_len;
        while (p < end && !c->aborted) {
            const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
            size_t llen = nl ? (size_t)(nl - p) : (size_t)(end - p);
            while (llen > 0 && (p[llen - 1] == '\r' || p[llen - 1] == '\n')) llen--;
            if (llen > 0 &&
                !(llen >= 5  && strncasecmp(p, "HTTP/", 5) == 0) &&
                !(llen >= 18 && strncasecmp(p, "Transfer-Encoding:", 18) == 0) &&
                !(llen >= 17 && strncasecmp(p, "Content-Encoding:", 17) == 0) &&
                !(llen >= 15 && strncasecmp(p, "Content-Length:", 15) == 0)) {
                _send_hdr_line(c, p, llen);
            }
            if (!nl) break;
            p = nl + 1;
        }
    }

    if (!c->aborted) {
        char clh[48];
        snprintf(clh, sizeof(clh), "Content-Length: %u", (unsigned)body_len);
        _send_hdr_line(c, clh, strlen(clh));
    }

    if (!c->aborted && !_has_header_prefix(resp_hdrs, resp_hdrs_len, "Content-Type:")) {
        char ch[96];
        const char *ct = ctype[0] ? ctype : _sniff_content_type(body, body_len, url_str);
        snprintf(ch, sizeof(ch), "Content-Type: %s", ct);
        _send_hdr_line(c, ch, strlen(ch));
    }

    /* Emit body in chunks */
    uint32_t sent = 0;
    while (sent < body_len && !c->aborted) {
        uint32_t chunk = body_len - sent;
        if (chunk > NS_DATA_CHUNK) chunk = NS_DATA_CHUNK;
        fetch_msg dm;
        dm.type = FETCH_DATA;
        dm.data.header_or_data.buf = body + sent;
        dm.data.header_or_data.len = chunk;
        _send_cb(c, &dm);
        sent += chunk;
    }

    if (!c->aborted) {
        fetch_msg fm;
        fm.type = FETCH_FINISHED;
        _send_cb(c, &fm);
    }

    free(resp_hdrs);
    free(body);
}

static void _finish_response(struct hackos_fetch_ctx *c, int rc, int status,
                             uint8_t *body, uint32_t body_len,
                             const char *ctype, char *location,
                             char *resp_hdrs, uint32_t resp_hdrs_len) {
    const char *url_str = nsurl_access(c->url);
    if (rc < 0 && status == 0) {
        fetch_msg m;
        m.type = FETCH_ERROR;
        m.data.error = "HTTP request failed";
        _send_cb(c, &m);
        return;
    }

    bool has_deflate_hdr = _hdr_value_contains_ci(resp_hdrs, resp_hdrs_len, "Content-Encoding:", "deflate");
    uint8_t *inf_alloc = NULL;

    if (body_len >= 18 && body[0] == 0x1Fu && body[1] == 0x8Bu && body[2] == 0x08u) {
        size_t inf_len = 0;
        inf_alloc = hackos_inflate_gzip(body, body_len, &inf_len);
        if (inf_alloc) {
            body = inf_alloc;
            body_len = (uint32_t)inf_len;
        }
    } else if (has_deflate_hdr && body_len >= 2) {
        size_t inf_len = 0;
        inf_alloc = hackos_inflate_deflate(body, body_len, &inf_len);
        if (inf_alloc) {
            body = inf_alloc;
            body_len = (uint32_t)inf_len;
        }
    }

    fetch_set_http_code(c->parent, status > 0 ? status : 200);

    if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
        if (location[0] == '\0') {
            _extract_html_redirect_href(body, body_len, location, 256);
        }
        if (location[0] != '\0') {
            char lh[300];
            snprintf(lh, sizeof(lh), "Location: %s", location);
            _send_hdr_line(c, lh, strlen(lh));
            if (!c->aborted) {
                fetch_msg rm;
                rm.type = FETCH_REDIRECT;
                rm.data.redirect = location;
                _send_cb(c, &rm);
            }
            free(inf_alloc);
            return;
        }
    }

    char sline[64];
    snprintf(sline, sizeof(sline), "HTTP/1.1 %d OK", status > 0 ? status : 200);
    _send_hdr_line(c, sline, strlen(sline));

    if (resp_hdrs && resp_hdrs_len > 0) {
        const char *p = resp_hdrs;
        const char *end = resp_hdrs + resp_hdrs_len;
        while (p < end && !c->aborted) {
            const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
            size_t llen = nl ? (size_t)(nl - p) : (size_t)(end - p);
            while (llen > 0 && (p[llen - 1] == '\r' || p[llen - 1] == '\n')) llen--;
            if (llen > 0 &&
                !(llen >= 5  && strncasecmp(p, "HTTP/", 5) == 0) &&
                !(llen >= 18 && strncasecmp(p, "Transfer-Encoding:", 18) == 0) &&
                !(llen >= 17 && strncasecmp(p, "Content-Encoding:", 17) == 0) &&
                !(llen >= 15 && strncasecmp(p, "Content-Length:", 15) == 0)) {
                _send_hdr_line(c, p, llen);
            }
            if (!nl) break;
            p = nl + 1;
        }
    }

    if (!c->aborted) {
        char clh[48];
        snprintf(clh, sizeof(clh), "Content-Length: %u", (unsigned)body_len);
        _send_hdr_line(c, clh, strlen(clh));
    }

    if (!c->aborted && !_has_header_prefix(resp_hdrs, resp_hdrs_len, "Content-Type:")) {
        char ch[96];
        const char *ct = (ctype && ctype[0]) ? ctype : _sniff_content_type(body, body_len, url_str);
        snprintf(ch, sizeof(ch), "Content-Type: %s", ct);
        _send_hdr_line(c, ch, strlen(ch));
    }

    /* Auto-save attachment / binary downloads to /DOWNLOADS/ on HackFS */
    if (!c->aborted && body && body_len > 0 && g_os && g_os->fs_write && g_os->fs_mkdir) {
        bool is_dl = _hdr_value_contains_ci(resp_hdrs, resp_hdrs_len, "Content-Disposition:", "attachment") ||
                     (ctype && (strncasecmp(ctype, "application/octet-stream", 24) == 0 ||
                                strncasecmp(ctype, "application/zip", 15) == 0 ||
                                strncasecmp(ctype, "application/pdf", 15) == 0 ||
                                strncasecmp(ctype, "application/x-hpk", 17) == 0));
        if (is_dl) {
            const char *base = strrchr(url_str, '/');
            base = (base && base[1]) ? (base + 1) : "download.bin";
            char fname[64];
            size_t fl = 0;
            while (base[fl] && base[fl] != '?' && base[fl] != '#' && fl < 48) {
                fname[fl] = base[fl];
                fl++;
            }
            fname[fl] = '\0';
            if (!fname[0]) strcpy(fname, "download.bin");
            char dpath[96];
            snprintf(dpath, sizeof(dpath), "/DOWNLOADS/%s", fname);
            g_os->fs_mkdir("/DOWNLOADS");
            if (g_os->fs_write(dpath, body, body_len) >= 0) {
                char msg[128];
                snprintf(msg, sizeof(msg), "Saved %s (%u B)", dpath, (unsigned)body_len);
                hackos_ns_set_status(msg);
            }
        }
    }

    uint32_t sent = 0;
    while (sent < body_len && !c->aborted) {
        uint32_t chunk = body_len - sent;
        if (chunk > NS_DATA_CHUNK) chunk = NS_DATA_CHUNK;
        fetch_msg dm;
        dm.type = FETCH_DATA;
        dm.data.header_or_data.buf = body + sent;
        dm.data.header_or_data.len = chunk;
        _send_cb(c, &dm);
        sent += chunk;
    }

    if (!c->aborted) {
        fetch_msg fm;
        fm.type = FETCH_FINISHED;
        _send_cb(c, &fm);
    }

    free(inf_alloc);
}

static void hhf_poll(lwc_string *scheme) {
    (void)scheme;
    if (g_hhf_polling || !g_http_ring) return;

    struct hackos_fetch_ctx *c = g_http_ring;
    if (c->locked) return;
    g_hhf_polling = true;

    /* Non-blocking async path (HackABI v3): never fall through to blocking _process_one */
    if (g_os && g_os->count >= 63u && g_os->http_async_start && g_os->http_async_poll) {
        if (c->aborted && c->async_id < 0) {
            RING_REMOVE(g_http_ring, c);
            fetch_remove_from_queues(c->parent);
            fetch_free(c->parent);
            g_hhf_polling = false;
            return;
        }
        if (c->async_id < 0 && !c->aborted) {
            HackHttpReq req;
            memset(&req, 0, sizeof(req));
            req.method = c->method;
            req.url = nsurl_access(c->url);
            req.req_headers = c->req_headers;
            req.req_body = c->req_body;
            req.req_body_len = c->req_body_len;
            req.flags = HTTP_F_NO_REDIRECT | HTTP_F_NO_PROGRESS;
            int jid = g_os->http_async_start(&req);
            if (jid >= 0) {
                c->async_id = jid;
                g_async_inflight++;
            }
            if (c->r_next != c) g_http_ring = c->r_next;
            g_hhf_polling = false;
            return;
        }
        if (c->async_id >= 0) {
            if (!g_poll_body) g_poll_body = (uint8_t *)malloc(NS_HTTP_BODY_CAP);
            if (!g_poll_hdrs) g_poll_hdrs = (char *)calloc(1, NS_HTTP_HDR_CAP);
            if (!g_poll_body) {
                if (g_os->http_async_cancel) g_os->http_async_cancel(c->async_id);
                c->async_id = -1;
                _async_done_progress();
                RING_REMOVE(g_http_ring, c);
                if (!c->aborted) {
                    fetch_msg m;
                    m.type = FETCH_ERROR;
                    m.data.error = "Out of memory allocating async HTTP buffer";
                    _send_cb(c, &m);
                }
                fetch_remove_from_queues(c->parent);
                fetch_free(c->parent);
                g_hhf_polling = false;
                return;
            }
            HackHttpResp resp;
            memset(&resp, 0, sizeof(resp));
            resp.body_buf = g_poll_body;
            resp.body_cap = NS_HTTP_BODY_CAP;
            resp.resp_headers_buf = g_poll_hdrs;
            resp.resp_headers_cap = g_poll_hdrs ? NS_HTTP_HDR_CAP : 0;
            int pr = g_os->http_async_poll(c->async_id, &resp);
            if (pr == 0) {
                /* Still downloading on worker thread: rotate ring so other jobs poll too */
                if (c->r_next != c) g_http_ring = c->r_next;
                g_hhf_polling = false;
                return;
            }
            c->async_id = -1;
            _async_done_progress();
            RING_REMOVE(g_http_ring, c);
            if (!c->aborted) {
                _finish_response(c, pr > 0 ? (int)resp.body_len : -1,
                                 resp.status, g_poll_body, resp.body_len,
                                 resp.content_type, resp.location,
                                 g_poll_hdrs, resp.resp_headers_len);
            }
            fetch_remove_from_queues(c->parent);
            fetch_free(c->parent);
            g_hhf_polling = false;
            return;
        }
    }

    RING_REMOVE(g_http_ring, c);

    if (!c->aborted) {
        _process_one(c);
    }

    fetch_remove_from_queues(c->parent);
    fetch_free(c->parent);
    g_hhf_polling = false;
}

void hackos_http_fetcher_cleanup(void) {
    if (g_http_ring) {
        struct hackos_fetch_ctx *start = g_http_ring;
        struct hackos_fetch_ctx *c = start;
        do {
            if (c->async_id >= 0 && g_os && g_os->count >= 63u && g_os->http_async_cancel) {
                g_os->http_async_cancel(c->async_id);
                c->async_id = -1;
            }
            c->aborted = true;
            c = c->r_next;
        } while (c && c != start);
    }
    free(g_poll_body);
    g_poll_body = NULL;
    free(g_poll_hdrs);
    g_poll_hdrs = NULL;
    g_async_inflight = 0;
    g_hhf_polling = false;
}

nserror hackos_http_fetcher_register(void) {
    static const struct fetcher_operation_table ops = {
        .initialise = hhf_init,
        .acceptable = hhf_acceptable,
        .setup      = hhf_setup,
        .start      = hhf_start,
        .abort      = hhf_abort,
        .free       = hhf_free,
        .poll       = hhf_poll,
        .finalise   = hhf_fini,
    };
    nserror err = fetcher_add(lwc_string_ref(corestring_lwc_http), &ops);
    if (err != NSERROR_OK) return err;
    return fetcher_add(lwc_string_ref(corestring_lwc_https), &ops);
}
