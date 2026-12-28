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

#define NS_HTTP_BODY_CAP   (1024u * 1024u)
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
    struct hackos_fetch_ctx *r_next;
    struct hackos_fetch_ctx *r_prev;
};

static struct hackos_fetch_ctx *g_http_ring = NULL;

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
    c->method = strdup(post_urlenc ? "POST" : "GET");
    if (post_urlenc) {
        c->req_body = strdup(post_urlenc);
        c->req_body_len = (uint32_t)strlen(post_urlenc);
    }

    /* Flatten optional NetSurf request headers into "Key: Val\r\n" */
    size_t hlen = 0;
    if (post_urlenc) hlen += 64;
    if (headers) {
        for (size_t i = 0; headers[i]; i++) hlen += strlen(headers[i]) + 2;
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
    (void)ctx;
    return true;
}

static void hhf_abort(void *ctx) {
    struct hackos_fetch_ctx *c = (struct hackos_fetch_ctx *)ctx;
    if (c) c->aborted = true;
}

static void hhf_free(void *ctx) {
    struct hackos_fetch_ctx *c = (struct hackos_fetch_ctx *)ctx;
    if (!c) return;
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

    fetch_set_http_code(c->parent, status > 0 ? status : 200);

    /* Handle HTTP redirects cleanly */
    if ((status == 301 || status == 302 || status == 303 || status == 307 || status == 308) &&
        location[0] != '\0') {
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

    /* Emit status line and response headers */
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
                !(llen >= 18 && strncasecmp(p, "Transfer-Encoding:", 18) == 0) &&
                !(llen >= 17 && strncasecmp(p, "Content-Encoding:", 17) == 0)) {
                _send_hdr_line(c, p, llen);
            }
            if (!nl) break;
            p = nl + 1;
        }
    }

    if (!c->aborted && !_has_header_prefix(resp_hdrs, resp_hdrs_len, "Content-Type:")) {
        char ch[96];
        snprintf(ch, sizeof(ch), "Content-Type: %s", ctype[0] ? ctype : "text/html");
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

static void hhf_poll(lwc_string *scheme) {
    (void)scheme;
    if (!g_http_ring) return;

    struct hackos_fetch_ctx *c = g_http_ring;
    if (c->locked) return;
    RING_REMOVE(g_http_ring, c);

    if (!c->aborted) {
        _process_one(c);
    }

    fetch_remove_from_queues(c->parent);
    fetch_free(c->parent);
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
