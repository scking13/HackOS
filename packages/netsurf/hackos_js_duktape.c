/*
 * HackOS 95 - NetSurf 3.11 JavaScript Engine Bridge (Upstream Duktape 2.x + libdom)
 *
 * Implements NetSurf's javascript/js.h interface directly against Duktape 2.x
 * and libdom without requiring nsgenbind (flex/bison), so it builds identically
 * on Windows --host-test and GitHub Actions CI (gcc -m32).
 */
#include "hackos_netsurf.h"

#include <dom/dom.h>
#include <dom/bindings/hubbub/parser.h>
#include <nsutils/time.h>

#include "utils/config.h"
#include "utils/corestrings.h"
#include "utils/errors.h"
#include "utils/libdom.h"
#include "utils/nsoption.h"
#include "utils/nsurl.h"
#include "utils/ring.h"
#include "content/content_protected.h"
#include "content/hlcache.h"
#include "content/urldb.h"
#include "desktop/gui_internal.h"
#include "html/html.h"
#include "html/private.h"
#include "html/box.h"
#include "html/box_construct.h"
#include "javascript/content.h"
#include "javascript/js.h"

#include "duktape.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdio.h>

/* Hidden internal property keys */
#define HK_THREADS    "\xffhk_threads"
#define HK_NODES      "\xffhk_nodes"
#define HK_NODE_PTR   "\xffhk_node"
#define HK_JS_THREAD  "\xffhk_thread"
#define HK_TIMERS     "\xffhk_timers"
#define HK_LISTENERS  "\xffhk_listeners"
#define HK_STORAGE_L  "\xffhk_local_storage"
#define HK_STORAGE_S  "\xffhk_session_storage"
#define HK_STYLE_NODE "\xffhk_style_node"
#define HK_XHR_URL    "\xffhk_xhr_url"
#define HK_XHR_METHOD "\xffhk_xhr_method"
#define HK_XHR_HDRS   "\xffhk_xhr_hdrs"

struct jsheap {
    duk_context *ctx;
    duk_uarridx_t next_thread;
    bool pending_destroy;
    unsigned int live_threads;
    uint64_t exec_start_time;
    uint64_t timeout_ms;
};

typedef struct JsTimer {
    struct jsthread *thread;
    size_t handle;
    int interval_ms;
    bool repeating;
    bool running;
    bool cancelled;
    struct JsTimer *next;
} JsTimer;

typedef struct JsDomListener {
    struct jsthread *thread;
    dom_node *node;
    dom_string *type;
    dom_event_listener *listener;
    struct JsDomListener *next;
} JsDomListener;

struct jsthread {
    jsheap *heap;
    duk_context *ctx;
    duk_uarridx_t thread_idx;
    struct browser_window *bw;
    struct html_content *htmlc;
    bool closed;
    bool pending_destroy;
    unsigned int in_use;
    size_t next_timer;
    JsTimer *timers;
    JsDomListener *listeners;
};

/* Last console output & error buffers (also inspectable by host tests) */
static char g_last_console[512];
static char g_last_error[512];

const char *hackos_js_last_console(void) { return g_last_console; }
const char *hackos_js_last_error(void)   { return g_last_error; }

static void _set_last_console(const char *s) {
    if (!s) s = "";
    strncpy(g_last_console, s, sizeof(g_last_console) - 1);
    g_last_console[sizeof(g_last_console) - 1] = '\0';
}

static void _set_last_error(const char *s) {
    if (!s) s = "";
    strncpy(g_last_error, s, sizeof(g_last_error) - 1);
    g_last_error[sizeof(g_last_error) - 1] = '\0';
}

/* Forward declarations */
static void _duk_destroyheap_now(jsheap *heap);
static void _duk_destroythread_now(jsthread *thread);
static void _push_node(duk_context *ctx, dom_node *node);
static dom_node *_get_node(duk_context *ctx, duk_idx_t idx);
static jsthread *_get_thread(duk_context *ctx);
static void _reset_exec_start(jsthread *t);
static void _clear_exec_start(jsthread *t);
static void _ensure_listener_registered(jsthread *t, dom_node *node, dom_string *type);

static struct browser_window *g_js_relayout_bw = NULL;
static bool g_js_relayout_pending = false;

static uint64_t _js_now_ms(void) {
    if (g_os && g_os->ticks_ms) return (uint64_t)g_os->ticks_ms();
    uint64_t now = 0;
    (void)nsu_getmonotonic_ms(&now);
    return now;
}

/* --- Timeout callback invoked by Duktape bytecode interpreter --- */
duk_bool_t dukky_check_timeout(void *udata) {
    jsheap *heap = (jsheap *)udata;
    if (!heap || heap->exec_start_time == 0) return 0;
    uint64_t now = _js_now_ms();
    return (now > heap->exec_start_time + heap->timeout_ms) ? 1 : 0;
}

static void _duk_fatal(void *udata, const char *msg) {
    (void)udata;
    _set_last_error(msg ? msg : "Duktape fatal error");
}

static void _reset_exec_start(jsthread *t) {
    if (!t || !t->heap) return;
    t->heap->exec_start_time = _js_now_ms();
}

static void _clear_exec_start(jsthread *t) {
    if (!t || !t->heap) return;
    t->heap->exec_start_time = 0;
}

static jsthread *_get_thread(duk_context *ctx) {
    duk_get_global_string(ctx, HK_JS_THREAD);
    jsthread *t = (jsthread *)duk_get_pointer(ctx, -1);
    duk_pop(ctx);
    return t;
}

static void _enter_thread(jsthread *t) {
    if (t) t->in_use++;
}

static void _leave_thread(jsthread *t) {
    if (!t || t->in_use == 0) return;
    t->in_use--;
    if (t->in_use == 0 && t->pending_destroy) {
        _duk_destroythread_now(t);
    }
}

/* --- Post-mutation DOM sync helper (debounced to once per _on_poll) --- */
static void _sync_after_dom_mutation(jsthread *t) {
    if (!t || !t->htmlc) return;
    html_content *htmlc = t->htmlc;
    if (htmlc->conversion_begun && htmlc->layout != NULL && htmlc->box_conversion_context == NULL) {
        if (t->bw) {
            g_js_relayout_bw = t->bw;
            g_js_relayout_pending = true;
        }
    }
    hackos_ns_mark_dirty();
}

void hackos_js_cancel_relayout(struct browser_window *bw) {
    if (!bw || g_js_relayout_bw == bw) {
        g_js_relayout_pending = false;
        g_js_relayout_bw = NULL;
    }
}

void hackos_js_flush_relayout(void) {
    if (!g_js_relayout_pending || !g_js_relayout_bw) return;
    struct browser_window *bw = g_js_relayout_bw;
    g_js_relayout_pending = false;
    g_js_relayout_bw = NULL;
    bool alive = false;
    if (g_ns_app) {
        for (int i = 0; i < g_ns_app->tab_count; i++) {
            if (g_ns_app->tabs[i].gw && g_ns_app->tabs[i].gw->bw == bw) {
                alive = true;
                break;
            }
        }
    }
    if (!alive) return;
    int vw = 746, vh = 466;
    hackos_ns_get_view_size(&vw, &vh);
    browser_window_reformat(bw, false, vw, vh);
    hackos_ns_mark_dirty();
}

/* --- Helper: call dom_string -> duk string and unref --- */
static void _push_dom_string_and_unref(duk_context *ctx, dom_string *ds) {
    if (!ds) {
        duk_push_string(ctx, "");
        return;
    }
    duk_push_lstring(ctx, dom_string_data(ds), dom_string_byte_length(ds));
    dom_string_unref(ds);
}

/* --- Helper: serialize node children to innerHTML --- */
static void _strbuf_append(char **buf, size_t *len, size_t *cap, const char *s, size_t n) {
    if (*len + n + 1 > *cap) {
        size_t ncap = (*cap == 0) ? 256 : *cap * 2;
        while (ncap < *len + n + 1) ncap *= 2;
        char *nb = (char *)realloc(*buf, ncap);
        if (!nb) return;
        *buf = nb;
        *cap = ncap;
    }
    if (n > 0) memcpy(*buf + *len, s, n);
    *len += n;
    (*buf)[*len] = '\0';
}

static void _serialize_node(dom_node *node, char **buf, size_t *len, size_t *cap) {
    if (!node) return;
    dom_node_type ntype = DOM_ELEMENT_NODE;
    if (dom_node_get_node_type(node, &ntype) != DOM_NO_ERR) return;

    if (ntype == DOM_TEXT_NODE) {
        dom_string *data = NULL;
        if (dom_node_get_text_content(node, &data) == DOM_NO_ERR && data) {
            _strbuf_append(buf, len, cap, dom_string_data(data), dom_string_byte_length(data));
            dom_string_unref(data);
        }
        return;
    }
    if (ntype == DOM_COMMENT_NODE) {
        dom_string *data = NULL;
        if (dom_node_get_node_value(node, &data) == DOM_NO_ERR && data) {
            _strbuf_append(buf, len, cap, "<!--", 4);
            _strbuf_append(buf, len, cap, dom_string_data(data), dom_string_byte_length(data));
            _strbuf_append(buf, len, cap, "-->", 3);
            dom_string_unref(data);
        }
        return;
    }
    if (ntype == DOM_ELEMENT_NODE) {
        dom_string *name = NULL;
        if (dom_node_get_node_name(node, &name) != DOM_NO_ERR || !name) return;
        _strbuf_append(buf, len, cap, "<", 1);
        _strbuf_append(buf, len, cap, dom_string_data(name), dom_string_byte_length(name));

        dom_namednodemap *attrs = NULL;
        if (dom_node_get_attributes(node, &attrs) == DOM_NO_ERR && attrs) {
            uint32_t count = 0;
            dom_namednodemap_get_length(attrs, &count);
            for (uint32_t i = 0; i < count; i++) {
                dom_node *attr = NULL;
                if (dom_namednodemap_item(attrs, i, &attr) == DOM_NO_ERR && attr) {
                    dom_string *an = NULL, *av = NULL;
                    dom_node_get_node_name(attr, &an);
                    dom_node_get_node_value(attr, &av);
                    if (an) {
                        _strbuf_append(buf, len, cap, " ", 1);
                        _strbuf_append(buf, len, cap, dom_string_data(an), dom_string_byte_length(an));
                        _strbuf_append(buf, len, cap, "=\"", 2);
                        if (av) {
                            _strbuf_append(buf, len, cap, dom_string_data(av), dom_string_byte_length(av));
                            dom_string_unref(av);
                        }
                        _strbuf_append(buf, len, cap, "\"", 1);
                        dom_string_unref(an);
                    }
                    dom_node_unref(attr);
                }
            }
            dom_namednodemap_unref(attrs);
        }
        _strbuf_append(buf, len, cap, ">", 1);

        dom_node *child = NULL;
        dom_node_get_first_child(node, &child);
        while (child) {
            _serialize_node(child, buf, len, cap);
            dom_node *next = NULL;
            dom_node_get_next_sibling(child, &next);
            dom_node_unref(child);
            child = next;
        }

        _strbuf_append(buf, len, cap, "</", 2);
        _strbuf_append(buf, len, cap, dom_string_data(name), dom_string_byte_length(name));
        _strbuf_append(buf, len, cap, ">", 1);
        dom_string_unref(name);
    }
}

/* --- Node finalizer (releases dom_node ref on GC) --- */
static duk_ret_t _node_finalizer(duk_context *ctx) {
    duk_get_prop_string(ctx, 0, HK_NODE_PTR);
    dom_node *node = (dom_node *)duk_get_pointer(ctx, -1);
    duk_pop(ctx);
    if (node) {
        duk_push_null(ctx);
        duk_put_prop_string(ctx, 0, HK_NODE_PTR);
        dom_node_unref(node);
    }
    return 0;
}

static dom_node *_get_node(duk_context *ctx, duk_idx_t idx) {
    if (!duk_is_object(ctx, idx)) return NULL;
    duk_get_prop_string(ctx, idx, HK_NODE_PTR);
    dom_node *n = (dom_node *)duk_get_pointer(ctx, -1);
    duk_pop(ctx);
    return n;
}

/* --- CSS style string helpers (get/set inline style properties) --- */
static void _camel_to_kebab(const char *in, char *out, size_t cap) {
    size_t j = 0;
    for (size_t i = 0; in[i] && j + 2 < cap; i++) {
        if (in[i] >= 'A' && in[i] <= 'Z') {
            out[j++] = '-';
            out[j++] = (char)(in[i] - 'A' + 'a');
        } else {
            out[j++] = in[i];
        }
    }
    out[j] = '\0';
}

static duk_ret_t _style_set_prop(duk_context *ctx) {
    duk_push_this(ctx);
    duk_get_prop_string(ctx, -1, HK_STYLE_NODE);
    dom_node *node = (dom_node *)duk_get_pointer(ctx, -1);
    duk_pop_2(ctx);
    if (!node) return 0;

    const char *raw_k = duk_safe_to_string(ctx, 0);
    const char *val = duk_safe_to_string(ctx, 1);
    char kbuf[128];
    _camel_to_kebab(raw_k, kbuf, sizeof(kbuf));

    dom_string *s_style = NULL, *cur = NULL;
    dom_string_create((const uint8_t *)"style", 5, &s_style);
    if (!s_style) return 0;
    dom_element_get_attribute((dom_element *)node, s_style, &cur);

    char out[1024];
    out[0] = '\0';
    size_t olen = 0;
    if (cur) {
        const char *p = dom_string_data(cur);
        const char *end = p + dom_string_byte_length(cur);
        while (p < end) {
            const char *semi = (const char *)memchr(p, ';', (size_t)(end - p));
            const char *seg_end = semi ? semi : end;
            while (p < seg_end && (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r')) p++;
            const char *colon = (const char *)memchr(p, ':', (size_t)(seg_end - p));
            if (colon) {
                size_t kn = (size_t)(colon - p);
                while (kn > 0 && (p[kn - 1] == ' ' || p[kn - 1] == '\t')) kn--;
                bool match = (kn == strlen(kbuf) && strncasecmp(p, kbuf, kn) == 0);
                if (!match) {
                    size_t sn = (size_t)(seg_end - p);
                    if (olen + sn + 3 < sizeof(out)) {
                        memcpy(out + olen, p, sn);
                        olen += sn;
                        out[olen++] = ';';
                        out[olen++] = ' ';
                        out[olen] = '\0';
                    }
                }
            }
            if (!semi) break;
            p = semi + 1;
        }
        dom_string_unref(cur);
    }
    if (val && val[0]) {
        int n = snprintf(out + olen, sizeof(out) - olen, "%s: %s;", kbuf, val);
        if (n > 0) olen += (size_t)n;
    }

    dom_string *new_val = NULL;
    dom_string_create((const uint8_t *)out, strlen(out), &new_val);
    if (new_val) {
        dom_element_set_attribute((dom_element *)node, s_style, new_val);
        dom_string_unref(new_val);
    }
    dom_string_unref(s_style);
    _sync_after_dom_mutation(_get_thread(ctx));
    return 0;
}

static duk_ret_t _style_get_prop(duk_context *ctx) {
    duk_push_this(ctx);
    duk_get_prop_string(ctx, -1, HK_STYLE_NODE);
    dom_node *node = (dom_node *)duk_get_pointer(ctx, -1);
    duk_pop_2(ctx);
    if (!node) { duk_push_string(ctx, ""); return 1; }

    const char *raw_k = duk_safe_to_string(ctx, 0);
    char kbuf[128];
    _camel_to_kebab(raw_k, kbuf, sizeof(kbuf));

    dom_string *s_style = NULL, *cur = NULL;
    dom_string_create((const uint8_t *)"style", 5, &s_style);
    if (!s_style) { duk_push_string(ctx, ""); return 1; }
    dom_element_get_attribute((dom_element *)node, s_style, &cur);
    dom_string_unref(s_style);
    if (!cur) { duk_push_string(ctx, ""); return 1; }

    const char *p = dom_string_data(cur);
    const char *end = p + dom_string_byte_length(cur);
    while (p < end) {
        const char *semi = (const char *)memchr(p, ';', (size_t)(end - p));
        const char *seg_end = semi ? semi : end;
        while (p < seg_end && (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r')) p++;
        const char *colon = (const char *)memchr(p, ':', (size_t)(seg_end - p));
        if (colon) {
            size_t kn = (size_t)(colon - p);
            while (kn > 0 && (p[kn - 1] == ' ' || p[kn - 1] == '\t')) kn--;
            if (kn == strlen(kbuf) && strncasecmp(p, kbuf, kn) == 0) {
                const char *vp = colon + 1;
                while (vp < seg_end && (*vp == ' ' || *vp == '\t')) vp++;
                const char *ve = seg_end;
                while (ve > vp && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
                duk_push_lstring(ctx, vp, (duk_size_t)(ve - vp));
                dom_string_unref(cur);
                return 1;
            }
        }
        if (!semi) break;
        p = semi + 1;
    }
    dom_string_unref(cur);
    duk_push_string(ctx, "");
    return 1;
}

static duk_ret_t _el_get_style(duk_context *ctx) {
    dom_node *node = _get_node(ctx, -1);
    duk_push_this(ctx);
    node = _get_node(ctx, -1);
    if (!node) { duk_push_object(ctx); return 1; }

    duk_push_object(ctx);
    duk_push_pointer(ctx, node);
    duk_put_prop_string(ctx, -2, HK_STYLE_NODE);
    duk_push_c_function(ctx, _style_set_prop, 2);
    duk_put_prop_string(ctx, -2, "setProperty");
    duk_push_c_function(ctx, _style_get_prop, 1);
    duk_put_prop_string(ctx, -2, "getPropertyValue");
    duk_push_c_function(ctx, _style_get_prop, 1);
    duk_put_prop_string(ctx, -2, "_get");
    duk_push_c_function(ctx, _style_set_prop, 2);
    duk_put_prop_string(ctx, -2, "_set");

    /* Return a lightweight Proxy so el.style.color = 'red' writes the style attr */
    if (duk_peval_string(ctx,
        "(function(o){"
        "return new Proxy(o,{get:function(t,k){"
        "if(k==='setProperty'||k==='getPropertyValue'||k==='cssText'||typeof k!=='string'||k.charCodeAt(0)===255)return t[k];"
        "return t._get(k);"
        "},set:function(t,k,v){"
        "if(typeof k==='string'&&k.charCodeAt(0)!==255){t._set(k,String(v));return true;}"
        "t[k]=v;return true;"
        "}});})") == 0) {
        duk_swap_top(ctx, -2);
        if (duk_pcall(ctx, 1) == 0) {
            return 1;
        }
    }
    duk_pop(ctx);
    return 1;
}

/* --- Element & Node property/method implementations --- */
static duk_ret_t _el_get_text_content(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) { duk_push_string(ctx, ""); return 1; }
    dom_string *s = NULL;
    if (dom_node_get_text_content(node, &s) == DOM_NO_ERR && s) {
        _push_dom_string_and_unref(ctx, s);
    } else {
        duk_push_string(ctx, "");
    }
    return 1;
}

static duk_ret_t _el_set_text_content(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) return 0;
    duk_size_t len = 0;
    const char *txt = duk_safe_to_lstring(ctx, 0, &len);
    dom_string *ds = NULL;
    if (dom_string_create((const uint8_t *)txt, len, &ds) == DOM_NO_ERR && ds) {
        dom_node_set_text_content(node, ds);
        dom_string_unref(ds);
        _sync_after_dom_mutation(_get_thread(ctx));
    }
    return 0;
}

static duk_ret_t _el_get_inner_html(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) { duk_push_string(ctx, ""); return 1; }
    char *buf = NULL;
    size_t len = 0, cap = 0;
    dom_node *child = NULL;
    dom_node_get_first_child(node, &child);
    while (child) {
        _serialize_node(child, &buf, &len, &cap);
        dom_node *next = NULL;
        dom_node_get_next_sibling(child, &next);
        dom_node_unref(child);
        child = next;
    }
    duk_push_lstring(ctx, buf ? buf : "", len);
    free(buf);
    return 1;
}

static duk_ret_t _el_set_inner_html(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) return 0;
    duk_size_t size = 0;
    const char *s = duk_safe_to_lstring(ctx, 0, &size);

    dom_document *doc = NULL;
    dom_hubbub_parser *parser = NULL;
    dom_document_fragment *fragment = NULL;
    dom_node *child = NULL, *html = NULL, *body = NULL;
    dom_nodelist *bodies = NULL;

    if (dom_node_get_owner_document(node, &doc) != DOM_NO_ERR || !doc) goto out;

    /* Remove existing children */
    while (dom_node_get_first_child(node, &child) == DOM_NO_ERR && child) {
        dom_node *rem = NULL;
        dom_node_remove_child(node, child, &rem);
        dom_node_unref(child);
        if (rem) dom_node_unref(rem);
        child = NULL;
    }

    if (size == 0) goto done_sync;

    dom_hubbub_parser_params params;
    memset(&params, 0, sizeof(params));
    params.enc = "UTF-8";
    params.fix_enc = true;
    params.enable_script = false;

    if (dom_hubbub_fragment_parser_create(&params, doc, &parser, &fragment) != DOM_HUBBUB_OK) goto out;
    if (dom_hubbub_parser_parse_chunk(parser, (const uint8_t *)s, size) != DOM_HUBBUB_OK) goto out;
    if (dom_hubbub_parser_completed(parser) != DOM_HUBBUB_OK) goto out;

    if (dom_node_get_first_child((dom_node *)fragment, &html) != DOM_NO_ERR || !html) goto out;
    if (dom_element_get_elements_by_tag_name((dom_element *)html, corestring_dom_BODY, &bodies) != DOM_NO_ERR || !bodies) goto out;
    if (dom_nodelist_item(bodies, 0, &body) != DOM_NO_ERR || !body) goto out;

    while (dom_node_get_first_child(body, &child) == DOM_NO_ERR && child) {
        dom_node *rem = NULL, *app = NULL;
        dom_node_remove_child(body, child, &rem);
        if (rem) dom_node_unref(rem);
        dom_node_append_child(node, child, &app);
        if (app) dom_node_unref(app);
        dom_node_unref(child);
        child = NULL;
    }

done_sync:
    _sync_after_dom_mutation(_get_thread(ctx));

out:
    if (child) dom_node_unref(child);
    if (body) dom_node_unref(body);
    if (bodies) dom_nodelist_unref(bodies);
    if (html) dom_node_unref(html);
    if (fragment) dom_node_unref(fragment);
    if (parser) dom_hubbub_parser_destroy(parser);
    if (doc) dom_node_unref(doc);
    return 0;
}

static duk_ret_t _el_get_attr(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) { duk_push_null(ctx); return 1; }
    duk_size_t len = 0;
    const char *name = duk_safe_to_lstring(ctx, 0, &len);
    dom_string *dn = NULL, *dv = NULL;
    if (dom_string_create((const uint8_t *)name, len, &dn) != DOM_NO_ERR || !dn) {
        duk_push_null(ctx);
        return 1;
    }
    dom_element_get_attribute((dom_element *)node, dn, &dv);
    dom_string_unref(dn);
    if (!dv) {
        duk_push_null(ctx);
    } else {
        _push_dom_string_and_unref(ctx, dv);
    }
    return 1;
}

static duk_ret_t _el_set_attr(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) return 0;
    duk_size_t klen = 0, vlen = 0;
    const char *k = duk_safe_to_lstring(ctx, 0, &klen);
    const char *v = duk_safe_to_lstring(ctx, 1, &vlen);
    dom_string *dk = NULL, *dv = NULL;
    if (dom_string_create((const uint8_t *)k, klen, &dk) == DOM_NO_ERR && dk) {
        if (dom_string_create((const uint8_t *)v, vlen, &dv) == DOM_NO_ERR && dv) {
            dom_element_set_attribute((dom_element *)node, dk, dv);
            dom_string_unref(dv);
        }
        dom_string_unref(dk);
        _sync_after_dom_mutation(_get_thread(ctx));
    }
    return 0;
}

static duk_ret_t _el_rem_attr(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) return 0;
    duk_size_t klen = 0;
    const char *k = duk_safe_to_lstring(ctx, 0, &klen);
    dom_string *dk = NULL;
    if (dom_string_create((const uint8_t *)k, klen, &dk) == DOM_NO_ERR && dk) {
        dom_element_remove_attribute((dom_element *)node, dk);
        dom_string_unref(dk);
        _sync_after_dom_mutation(_get_thread(ctx));
    }
    return 0;
}

static duk_ret_t _el_has_attr(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) { duk_push_boolean(ctx, 0); return 1; }
    duk_size_t klen = 0;
    const char *k = duk_safe_to_lstring(ctx, 0, &klen);
    dom_string *dk = NULL;
    bool has = false;
    if (dom_string_create((const uint8_t *)k, klen, &dk) == DOM_NO_ERR && dk) {
        dom_element_has_attribute((dom_element *)node, dk, &has);
        dom_string_unref(dk);
    }
    duk_push_boolean(ctx, has ? 1 : 0);
    return 1;
}

static duk_ret_t _el_get_str_prop(duk_context *ctx, const char *attr_name) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) { duk_push_string(ctx, ""); return 1; }
    dom_string *dk = NULL, *dv = NULL;
    if (dom_string_create((const uint8_t *)attr_name, strlen(attr_name), &dk) != DOM_NO_ERR || !dk) {
        duk_push_string(ctx, "");
        return 1;
    }
    dom_element_get_attribute((dom_element *)node, dk, &dv);
    dom_string_unref(dk);
    if (dv) _push_dom_string_and_unref(ctx, dv);
    else duk_push_string(ctx, "");
    return 1;
}

static duk_ret_t _el_set_str_prop(duk_context *ctx, const char *attr_name) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) return 0;
    duk_size_t vlen = 0;
    const char *v = duk_safe_to_lstring(ctx, 0, &vlen);
    dom_string *dk = NULL, *dv = NULL;
    if (dom_string_create((const uint8_t *)attr_name, strlen(attr_name), &dk) == DOM_NO_ERR && dk) {
        if (dom_string_create((const uint8_t *)v, vlen, &dv) == DOM_NO_ERR && dv) {
            dom_element_set_attribute((dom_element *)node, dk, dv);
            dom_string_unref(dv);
        }
        dom_string_unref(dk);
        _sync_after_dom_mutation(_get_thread(ctx));
    }
    return 0;
}

#define DEF_ATTR_PROP(fn, attr) \
    static duk_ret_t _el_get_##fn(duk_context *ctx) { return _el_get_str_prop(ctx, attr); } \
    static duk_ret_t _el_set_##fn(duk_context *ctx) { return _el_set_str_prop(ctx, attr); }

DEF_ATTR_PROP(id, "id")
DEF_ATTR_PROP(class, "class")
DEF_ATTR_PROP(value, "value")
DEF_ATTR_PROP(href, "href")
DEF_ATTR_PROP(src, "src")
DEF_ATTR_PROP(name, "name")
DEF_ATTR_PROP(type, "type")

static duk_ret_t _el_get_node_name(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) { duk_push_string(ctx, ""); return 1; }
    dom_string *s = NULL;
    if (dom_node_get_node_name(node, &s) == DOM_NO_ERR && s) _push_dom_string_and_unref(ctx, s);
    else duk_push_string(ctx, "");
    return 1;
}

static duk_ret_t _el_get_node_type(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    dom_node_type nt = DOM_ELEMENT_NODE;
    if (node) dom_node_get_node_type(node, &nt);
    duk_push_int(ctx, (duk_int_t)nt);
    return 1;
}

static duk_ret_t _el_get_parent(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    dom_node *p = NULL;
    if (node && dom_node_get_parent_node(node, &p) == DOM_NO_ERR && p) {
        _push_node(ctx, p);
        dom_node_unref(p);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_get_first_child(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    dom_node *c = NULL;
    if (node && dom_node_get_first_child(node, &c) == DOM_NO_ERR && c) {
        _push_node(ctx, c);
        dom_node_unref(c);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_get_last_child(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    dom_node *c = NULL;
    if (node && dom_node_get_last_child(node, &c) == DOM_NO_ERR && c) {
        _push_node(ctx, c);
        dom_node_unref(c);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_get_next_sib(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    dom_node *c = NULL;
    if (node && dom_node_get_next_sibling(node, &c) == DOM_NO_ERR && c) {
        _push_node(ctx, c);
        dom_node_unref(c);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_get_prev_sib(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    dom_node *c = NULL;
    if (node && dom_node_get_previous_sibling(node, &c) == DOM_NO_ERR && c) {
        _push_node(ctx, c);
        dom_node_unref(c);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_get_children(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    duk_push_array(ctx);
    if (!node) return 1;
    duk_uarridx_t idx = 0;
    dom_node *c = NULL;
    dom_node_get_first_child(node, &c);
    while (c) {
        dom_node_type nt = DOM_ELEMENT_NODE;
        if (dom_node_get_node_type(c, &nt) == DOM_NO_ERR && nt == DOM_ELEMENT_NODE) {
            _push_node(ctx, c);
            duk_put_prop_index(ctx, -2, idx++);
        }
        dom_node *n = NULL;
        dom_node_get_next_sibling(c, &n);
        dom_node_unref(c);
        c = n;
    }
    return 1;
}

static duk_ret_t _el_get_child_nodes(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    duk_push_array(ctx);
    if (!node) return 1;
    duk_uarridx_t idx = 0;
    dom_node *c = NULL;
    dom_node_get_first_child(node, &c);
    while (c) {
        _push_node(ctx, c);
        duk_put_prop_index(ctx, -2, idx++);
        dom_node *n = NULL;
        dom_node_get_next_sibling(c, &n);
        dom_node_unref(c);
        c = n;
    }
    return 1;
}

static duk_ret_t _el_append_child(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *parent = _get_node(ctx, -1);
    dom_node *child = _get_node(ctx, 0);
    if (!parent || !child) { duk_push_null(ctx); return 1; }
    dom_node *out = NULL;
    if (dom_node_append_child(parent, child, &out) == DOM_NO_ERR && out) {
        _push_node(ctx, out);
        dom_node_unref(out);
        _sync_after_dom_mutation(_get_thread(ctx));
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_insert_before(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *parent = _get_node(ctx, -1);
    dom_node *child = _get_node(ctx, 0);
    dom_node *ref = _get_node(ctx, 1);
    if (!parent || !child) { duk_push_null(ctx); return 1; }
    dom_node *out = NULL;
    if (dom_node_insert_before(parent, child, ref, &out) == DOM_NO_ERR && out) {
        _push_node(ctx, out);
        dom_node_unref(out);
        _sync_after_dom_mutation(_get_thread(ctx));
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_remove_child(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *parent = _get_node(ctx, -1);
    dom_node *child = _get_node(ctx, 0);
    if (!parent || !child) { duk_push_null(ctx); return 1; }
    dom_node *out = NULL;
    if (dom_node_remove_child(parent, child, &out) == DOM_NO_ERR && out) {
        _push_node(ctx, out);
        dom_node_unref(out);
        _sync_after_dom_mutation(_get_thread(ctx));
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_remove(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) return 0;
    dom_node *parent = NULL;
    if (dom_node_get_parent_node(node, &parent) == DOM_NO_ERR && parent) {
        dom_node *out = NULL;
        dom_node_remove_child(parent, node, &out);
        if (out) dom_node_unref(out);
        dom_node_unref(parent);
        _sync_after_dom_mutation(_get_thread(ctx));
    }
    return 0;
}

static duk_ret_t _el_get_by_tag(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    duk_push_array(ctx);
    if (!node) return 1;
    duk_size_t len = 0;
    const char *tag = duk_safe_to_lstring(ctx, 0, &len);
    dom_string *dtag = NULL;
    if (dom_string_create((const uint8_t *)tag, len, &dtag) != DOM_NO_ERR || !dtag) return 1;

    dom_nodelist *nl = NULL;
    dom_node_type nt = DOM_ELEMENT_NODE;
    dom_node_get_node_type(node, &nt);
    dom_exception exc = (nt == DOM_DOCUMENT_NODE)
        ? dom_document_get_elements_by_tag_name((dom_document *)node, dtag, &nl)
        : dom_element_get_elements_by_tag_name((dom_element *)node, dtag, &nl);
    dom_string_unref(dtag);
    if (exc != DOM_NO_ERR || !nl) return 1;

    uint32_t count = 0;
    dom_nodelist_get_length(nl, &count);
    for (uint32_t i = 0; i < count; i++) {
        dom_node *item = NULL;
        if (dom_nodelist_item(nl, i, &item) == DOM_NO_ERR && item) {
            _push_node(ctx, item);
            duk_put_prop_index(ctx, -2, i);
            dom_node_unref(item);
        }
    }
    dom_nodelist_unref(nl);
    return 1;
}

static void _collect_by_class(duk_context *ctx, dom_node *root, const char *cls, duk_uarridx_t *idx) {
    if (!root || !cls || !cls[0]) return;
    dom_node_type nt = DOM_ELEMENT_NODE;
    if (dom_node_get_node_type(root, &nt) != DOM_NO_ERR) return;
    if (nt == DOM_ELEMENT_NODE) {
        dom_string *val = NULL;
        if (dom_element_get_attribute((dom_element *)root, corestring_dom_class, &val) == DOM_NO_ERR && val) {
            const char *s = dom_string_data(val);
            size_t slen = dom_string_byte_length(val);
            size_t clen = strlen(cls);
            size_t p = 0;
            while (p < slen) {
                while (p < slen && (s[p] == ' ' || s[p] == '\t' || s[p] == '\n' || s[p] == '\r')) p++;
                size_t st = p;
                while (p < slen && !(s[p] == ' ' || s[p] == '\t' || s[p] == '\n' || s[p] == '\r')) p++;
                if (p - st == clen && memcmp(s + st, cls, clen) == 0) {
                    _push_node(ctx, root);
                    duk_put_prop_index(ctx, -2, (*idx)++);
                    break;
                }
            }
            dom_string_unref(val);
        }
    }
    dom_node *c = NULL;
    dom_node_get_first_child(root, &c);
    while (c) {
        _collect_by_class(ctx, c, cls, idx);
        dom_node *n = NULL;
        dom_node_get_next_sibling(c, &n);
        dom_node_unref(c);
        c = n;
    }
}

static duk_ret_t _el_get_by_class(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    duk_push_array(ctx);
    if (!node) return 1;
    const char *cls = duk_safe_to_string(ctx, 0);
    duk_uarridx_t idx = 0;
    _collect_by_class(ctx, node, cls, &idx);
    return 1;
}

static duk_ret_t _el_query_selector(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node) { duk_push_null(ctx); return 1; }
    const char *sel = duk_safe_to_string(ctx, 0);
    if (!sel || !sel[0]) { duk_push_null(ctx); return 1; }
    if (sel[0] == '#') {
        jsthread *t = _get_thread(ctx);
        if (t && t->htmlc && t->htmlc->document) {
            dom_string *id = NULL;
            dom_element *el = NULL;
            if (dom_string_create((const uint8_t *)(sel + 1), strlen(sel + 1), &id) == DOM_NO_ERR && id) {
                dom_document_get_element_by_id(t->htmlc->document, id, &el);
                dom_string_unref(id);
                if (el) {
                    _push_node(ctx, (dom_node *)el);
                    dom_node_unref(el);
                    return 1;
                }
            }
        }
        duk_push_null(ctx);
        return 1;
    }
    if (sel[0] == '.') {
        duk_push_array(ctx);
        duk_uarridx_t idx = 0;
        _collect_by_class(ctx, node, sel + 1, &idx);
        if (idx > 0) {
            duk_get_prop_index(ctx, -1, 0);
            return 1;
        }
        duk_push_null(ctx);
        return 1;
    }
    /* Tag selector */
    duk_push_c_function(ctx, _el_get_by_tag, 1);
    duk_push_this(ctx);
    duk_push_string(ctx, sel);
    duk_call_method(ctx, 1);
    if (duk_get_length(ctx, -1) > 0) {
        duk_get_prop_index(ctx, -1, 0);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _el_query_selector_all(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    duk_push_array(ctx);
    if (!node) return 1;
    const char *sel = duk_safe_to_string(ctx, 0);
    if (!sel || !sel[0]) return 1;
    if (sel[0] == '.') {
        duk_uarridx_t idx = 0;
        _collect_by_class(ctx, node, sel + 1, &idx);
        return 1;
    }
    if (sel[0] == '#') {
        jsthread *t = _get_thread(ctx);
        if (t && t->htmlc && t->htmlc->document) {
            dom_string *id = NULL;
            dom_element *el = NULL;
            if (dom_string_create((const uint8_t *)(sel + 1), strlen(sel + 1), &id) == DOM_NO_ERR && id) {
                dom_document_get_element_by_id(t->htmlc->document, id, &el);
                dom_string_unref(id);
                if (el) {
                    _push_node(ctx, (dom_node *)el);
                    duk_put_prop_index(ctx, -2, 0);
                    dom_node_unref(el);
                }
            }
        }
        return 1;
    }
    duk_pop(ctx);
    duk_push_c_function(ctx, _el_get_by_tag, 1);
    duk_push_this(ctx);
    duk_push_string(ctx, sel);
    duk_call_method(ctx, 1);
    return 1;
}

static duk_ret_t _el_add_event_listener(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    if (!node || !duk_is_function(ctx, 1)) return 0;
    const char *type = duk_safe_to_string(ctx, 0);
    if (!type || !type[0]) return 0;

    duk_get_prop_string(ctx, -1, HK_LISTENERS);
    if (!duk_is_object(ctx, -1)) {
        duk_pop(ctx);
        duk_push_object(ctx);
        duk_dup(ctx, -1);
        duk_put_prop_string(ctx, -3, HK_LISTENERS);
    }
    duk_get_prop_string(ctx, -1, type);
    if (!duk_is_array(ctx, -1)) {
        duk_pop(ctx);
        duk_push_array(ctx);
        duk_dup(ctx, -1);
        duk_put_prop_string(ctx, -3, type);
    }
    duk_uarridx_t len = (duk_uarridx_t)duk_get_length(ctx, -1);
    duk_dup(ctx, 1);
    duk_put_prop_index(ctx, -2, len);
    duk_pop_3(ctx);

    jsthread *t = _get_thread(ctx);
    if (t) {
        dom_string *dt = NULL;
        if (dom_string_create((const uint8_t *)type, strlen(type), &dt) == DOM_NO_ERR && dt) {
            _ensure_listener_registered(t, node, dt);
            dom_string_unref(dt);
        }
    }
    return 0;
}

static duk_ret_t _el_click(duk_context *ctx) {
    duk_push_this(ctx);
    dom_node *node = _get_node(ctx, -1);
    jsthread *t = _get_thread(ctx);
    if (t && node) {
        js_fire_event(t, "click", t->htmlc ? t->htmlc->document : NULL, node);
    }
    return 0;
}

static duk_ret_t _doc_get_element_by_id(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc || !t->htmlc->document) { duk_push_null(ctx); return 1; }
    duk_size_t len = 0;
    const char *id = duk_safe_to_lstring(ctx, 0, &len);
    dom_string *did = NULL;
    dom_element *el = NULL;
    if (dom_string_create((const uint8_t *)id, len, &did) != DOM_NO_ERR || !did) {
        duk_push_null(ctx);
        return 1;
    }
    dom_document_get_element_by_id(t->htmlc->document, did, &el);
    dom_string_unref(did);
    if (el) {
        _push_node(ctx, (dom_node *)el);
        dom_node_unref(el);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _doc_create_element(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc || !t->htmlc->document) { duk_push_null(ctx); return 1; }
    duk_size_t len = 0;
    const char *tag = duk_safe_to_lstring(ctx, 0, &len);
    dom_string *dtag = NULL;
    dom_element *el = NULL;
    if (dom_string_create((const uint8_t *)tag, len, &dtag) != DOM_NO_ERR || !dtag) {
        duk_push_null(ctx);
        return 1;
    }
    if (dom_document_create_element_ns(t->htmlc->document, corestring_dom_html_namespace, dtag, &el) == DOM_NO_ERR && el) {
        dom_string_unref(dtag);
        _push_node(ctx, (dom_node *)el);
        dom_node_unref(el);
        return 1;
    }
    dom_string_unref(dtag);
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _doc_create_text(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc || !t->htmlc->document) { duk_push_null(ctx); return 1; }
    duk_size_t len = 0;
    const char *txt = duk_safe_to_lstring(ctx, 0, &len);
    dom_string *ds = NULL;
    dom_text *tn = NULL;
    if (dom_string_create((const uint8_t *)txt, len, &ds) != DOM_NO_ERR || !ds) {
        duk_push_null(ctx);
        return 1;
    }
    if (dom_document_create_text_node(t->htmlc->document, ds, &tn) == DOM_NO_ERR && tn) {
        dom_string_unref(ds);
        _push_node(ctx, (dom_node *)tn);
        dom_node_unref(tn);
        return 1;
    }
    dom_string_unref(ds);
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _doc_write_common(duk_context *ctx, bool add_nl) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc || !t->htmlc->parser) return 0;
    int nargs = duk_get_top(ctx);
    for (int i = 0; i < nargs; i++) duk_safe_to_string(ctx, i);
    duk_concat(ctx, nargs);
    duk_size_t len = 0;
    const char *txt = duk_safe_to_lstring(ctx, 0, &len);
    if (len > 0) {
        dom_hubbub_parser_insert_chunk(t->htmlc->parser, (const uint8_t *)txt, len);
    }
    if (add_nl) {
        static const uint8_t nl[] = "\n";
        dom_hubbub_parser_insert_chunk(t->htmlc->parser, nl, 1);
    }
    return 0;
}

static duk_ret_t _doc_write(duk_context *ctx)   { return _doc_write_common(ctx, false); }
static duk_ret_t _doc_writeln(duk_context *ctx) { return _doc_write_common(ctx, true); }

static duk_ret_t _doc_get_title(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc) { duk_push_string(ctx, ""); return 1; }
    if (t->htmlc->title) {
        dom_string *s = NULL;
        if (dom_node_get_text_content(t->htmlc->title, &s) == DOM_NO_ERR && s) {
            _push_dom_string_and_unref(ctx, s);
            return 1;
        }
    }
    const char *ct = content__get_title(&t->htmlc->base);
    duk_push_string(ctx, ct ? ct : "");
    return 1;
}

static duk_ret_t _doc_set_title(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc) return 0;
    const char *title = duk_safe_to_string(ctx, 0);
    content__set_title(&t->htmlc->base, title ? title : "");
    if (t->htmlc->title) {
        dom_string *ds = NULL;
        if (dom_string_create((const uint8_t *)title, strlen(title), &ds) == DOM_NO_ERR && ds) {
            dom_node_set_text_content(t->htmlc->title, ds);
            dom_string_unref(ds);
        }
    }
    hackos_ns_mark_dirty();
    return 0;
}

static duk_ret_t _doc_get_body(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc || !t->htmlc->document) { duk_push_null(ctx); return 1; }
    dom_nodelist *nl = NULL;
    if (dom_document_get_elements_by_tag_name(t->htmlc->document, corestring_dom_BODY, &nl) == DOM_NO_ERR && nl) {
        dom_node *n = NULL;
        dom_nodelist_item(nl, 0, &n);
        dom_nodelist_unref(nl);
        if (n) {
            _push_node(ctx, n);
            dom_node_unref(n);
            return 1;
        }
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _doc_get_head(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc || !t->htmlc->document) { duk_push_null(ctx); return 1; }
    dom_nodelist *nl = NULL;
    if (dom_document_get_elements_by_tag_name(t->htmlc->document, corestring_dom_HEAD, &nl) == DOM_NO_ERR && nl) {
        dom_node *n = NULL;
        dom_nodelist_item(nl, 0, &n);
        dom_nodelist_unref(nl);
        if (n) {
            _push_node(ctx, n);
            dom_node_unref(n);
            return 1;
        }
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _doc_get_docel(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc || !t->htmlc->document) { duk_push_null(ctx); return 1; }
    dom_element *el = NULL;
    if (dom_document_get_document_element(t->htmlc->document, &el) == DOM_NO_ERR && el) {
        _push_node(ctx, (dom_node *)el);
        dom_node_unref(el);
        return 1;
    }
    duk_push_null(ctx);
    return 1;
}

static duk_ret_t _doc_get_cookie(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc) { duk_push_string(ctx, ""); return 1; }
    char *c = urldb_get_cookie(llcache_handle_get_url(t->htmlc->base.llcache), false);
    if (c) {
        duk_push_string(ctx, c);
        free(c);
    } else {
        duk_push_string(ctx, "");
    }
    return 1;
}

static duk_ret_t _doc_set_cookie(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->htmlc) return 0;
    const char *c = duk_safe_to_string(ctx, 0);
    if (c) {
        urldb_set_cookie(c, llcache_handle_get_url(t->htmlc->base.llcache), NULL);
    }
    return 0;
}

static duk_ret_t _doc_get_ready_state(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (t && t->htmlc && t->htmlc->parse_completed) duk_push_string(ctx, "complete");
    else duk_push_string(ctx, "loading");
    return 1;
}

static duk_ret_t _doc_get_url(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (t && t->htmlc && t->htmlc->base_url) duk_push_string(ctx, nsurl_access(t->htmlc->base_url));
    else duk_push_string(ctx, "");
    return 1;
}

/* Helper to attach a JS accessor property (getter + optional setter) */
static void _def_prop(duk_context *ctx, duk_idx_t obj_idx, const char *name,
                      duk_c_function getter, duk_c_function setter) {
    obj_idx = duk_normalize_index(ctx, obj_idx);
    duk_push_string(ctx, name);
    duk_uint_t flags = DUK_DEFPROP_HAVE_CONFIGURABLE | DUK_DEFPROP_CONFIGURABLE;
    if (getter) {
        duk_push_c_function(ctx, getter, 0);
        flags |= DUK_DEFPROP_HAVE_GETTER;
    }
    if (setter) {
        duk_push_c_function(ctx, setter, 1);
        flags |= DUK_DEFPROP_HAVE_SETTER;
    }
    duk_def_prop(ctx, obj_idx, flags);
}

static void _decorate_node_obj(duk_context *ctx, duk_idx_t idx, dom_node *node) {
    idx = duk_normalize_index(ctx, idx);
    duk_push_pointer(ctx, node);
    duk_put_prop_string(ctx, idx, HK_NODE_PTR);
    duk_push_c_function(ctx, _node_finalizer, 1);
    duk_set_finalizer(ctx, idx);

    _def_prop(ctx, idx, "nodeName", _el_get_node_name, NULL);
    _def_prop(ctx, idx, "tagName", _el_get_node_name, NULL);
    _def_prop(ctx, idx, "nodeType", _el_get_node_type, NULL);
    _def_prop(ctx, idx, "textContent", _el_get_text_content, _el_set_text_content);
    _def_prop(ctx, idx, "innerText", _el_get_text_content, _el_set_text_content);
    _def_prop(ctx, idx, "innerHTML", _el_get_inner_html, _el_set_inner_html);
    _def_prop(ctx, idx, "id", _el_get_id, _el_set_id);
    _def_prop(ctx, idx, "className", _el_get_class, _el_set_class);
    _def_prop(ctx, idx, "value", _el_get_value, _el_set_value);
    _def_prop(ctx, idx, "href", _el_get_href, _el_set_href);
    _def_prop(ctx, idx, "src", _el_get_src, _el_set_src);
    _def_prop(ctx, idx, "name", _el_get_name, _el_set_name);
    _def_prop(ctx, idx, "type", _el_get_type, _el_set_type);
    _def_prop(ctx, idx, "style", _el_get_style, NULL);
    _def_prop(ctx, idx, "parentNode", _el_get_parent, NULL);
    _def_prop(ctx, idx, "parentElement", _el_get_parent, NULL);
    _def_prop(ctx, idx, "firstChild", _el_get_first_child, NULL);
    _def_prop(ctx, idx, "lastChild", _el_get_last_child, NULL);
    _def_prop(ctx, idx, "nextSibling", _el_get_next_sib, NULL);
    _def_prop(ctx, idx, "previousSibling", _el_get_prev_sib, NULL);
    _def_prop(ctx, idx, "children", _el_get_children, NULL);
    _def_prop(ctx, idx, "childNodes", _el_get_child_nodes, NULL);

    duk_push_c_function(ctx, _el_get_attr, 1);         duk_put_prop_string(ctx, idx, "getAttribute");
    duk_push_c_function(ctx, _el_set_attr, 2);         duk_put_prop_string(ctx, idx, "setAttribute");
    duk_push_c_function(ctx, _el_rem_attr, 1);         duk_put_prop_string(ctx, idx, "removeAttribute");
    duk_push_c_function(ctx, _el_has_attr, 1);         duk_put_prop_string(ctx, idx, "hasAttribute");
    duk_push_c_function(ctx, _el_append_child, 1);     duk_put_prop_string(ctx, idx, "appendChild");
    duk_push_c_function(ctx, _el_insert_before, 2);    duk_put_prop_string(ctx, idx, "insertBefore");
    duk_push_c_function(ctx, _el_remove_child, 1);     duk_put_prop_string(ctx, idx, "removeChild");
    duk_push_c_function(ctx, _el_remove, 0);           duk_put_prop_string(ctx, idx, "remove");
    duk_push_c_function(ctx, _el_get_by_tag, 1);       duk_put_prop_string(ctx, idx, "getElementsByTagName");
    duk_push_c_function(ctx, _el_get_by_class, 1);     duk_put_prop_string(ctx, idx, "getElementsByClassName");
    duk_push_c_function(ctx, _el_query_selector, 1);   duk_put_prop_string(ctx, idx, "querySelector");
    duk_push_c_function(ctx, _el_query_selector_all, 1); duk_put_prop_string(ctx, idx, "querySelectorAll");
    duk_push_c_function(ctx, _el_add_event_listener, 3); duk_put_prop_string(ctx, idx, "addEventListener");
    duk_push_c_function(ctx, _el_click, 0);            duk_put_prop_string(ctx, idx, "click");
}

static void _push_node(duk_context *ctx, dom_node *node) {
    if (!node) { duk_push_null(ctx); return; }
    duk_get_global_string(ctx, HK_NODES);
    duk_push_pointer(ctx, node);
    duk_get_prop(ctx, -2);
    if (!duk_is_undefined(ctx, -1)) {
        duk_remove(ctx, -2);
        return;
    }
    duk_pop(ctx); /* pop undefined */

    dom_node_ref(node);
    duk_push_object(ctx);
    _decorate_node_obj(ctx, -1, node);

    /* Store in cache */
    duk_push_pointer(ctx, node);
    duk_dup(ctx, -2);
    duk_put_prop(ctx, -4);
    duk_remove(ctx, -2); /* remove cache table */
}

/* --- Console, Alert, Timers, Location, Storage, XHR --- */
static duk_ret_t _console_log(duk_context *ctx) {
    int n = duk_get_top(ctx);
    char buf[512];
    size_t pos = 0;
    for (int i = 0; i < n && pos + 2 < sizeof(buf); i++) {
        if (i > 0) buf[pos++] = ' ';
        const char *s = duk_safe_to_string(ctx, i);
        if (s) {
            size_t sl = strlen(s);
            if (sl > sizeof(buf) - pos - 1) sl = sizeof(buf) - pos - 1;
            memcpy(buf + pos, s, sl);
            pos += sl;
        }
    }
    buf[pos] = '\0';
    _set_last_console(buf);
    return 0;
}

static duk_ret_t _win_alert(duk_context *ctx) {
    const char *msg = duk_get_top(ctx) > 0 ? duk_safe_to_string(ctx, 0) : "";
    char status[NS_STATUS_MAX];
    snprintf(status, sizeof(status), "JS Alert: %s", msg ? msg : "");
    hackos_ns_set_status(status);
    _set_last_console(status);
    return 0;
}

static duk_ret_t _win_confirm(duk_context *ctx) {
    (void)_win_alert(ctx);
    duk_push_boolean(ctx, 1);
    return 1;
}

static duk_ret_t _win_prompt(duk_context *ctx) {
    if (duk_get_top(ctx) >= 2) {
        duk_dup(ctx, 1);
    } else {
        duk_push_string(ctx, "");
    }
    return 1;
}

static void _timer_cb(void *p) {
    JsTimer *tm = (JsTimer *)p;
    if (!tm || tm->cancelled || !tm->thread || tm->thread->closed || tm->thread->pending_destroy) return;
    jsthread *t = tm->thread;
    duk_context *ctx = t->ctx;

    tm->running = true;
    _enter_thread(t);
    _reset_exec_start(t);

    duk_get_global_string(ctx, HK_TIMERS);
    duk_get_prop_index(ctx, -1, (duk_uarridx_t)tm->handle);
    if (duk_is_function(ctx, -1)) {
        if (duk_pcall(ctx, 0) != DUK_EXEC_SUCCESS) {
            _set_last_error(duk_safe_to_string(ctx, -1));
        }
    } else if (duk_is_string(ctx, -1)) {
        const char *code = duk_get_string(ctx, -1);
        if (code && duk_peval_string(ctx, code) != DUK_EXEC_SUCCESS) {
            _set_last_error(duk_safe_to_string(ctx, -1));
        }
    }
    duk_pop_2(ctx);

    _clear_exec_start(t);
    tm->running = false;

    if (tm->repeating && !tm->cancelled && !t->closed && !t->pending_destroy && guit && guit->misc && guit->misc->schedule) {
        guit->misc->schedule(tm->interval_ms, _timer_cb, tm);
    } else {
        duk_get_global_string(ctx, HK_TIMERS);
        duk_del_prop_index(ctx, -1, (duk_uarridx_t)tm->handle);
        duk_pop(ctx);
        /* Unlink & free */
        JsTimer **pp = &t->timers;
        while (*pp) {
            if (*pp == tm) { *pp = tm->next; break; }
            pp = &(*pp)->next;
        }
        free(tm);
    }

    _sync_after_dom_mutation(t);
    _leave_thread(t);
}

static duk_ret_t _schedule_timer(duk_context *ctx, bool repeating) {
    jsthread *t = _get_thread(ctx);
    if (!t || t->closed || t->pending_destroy || !guit || !guit->misc || !guit->misc->schedule) {
        duk_push_int(ctx, 0);
        return 1;
    }
    if (!duk_is_function(ctx, 0) && !duk_is_string(ctx, 0)) {
        duk_push_int(ctx, 0);
        return 1;
    }
    int delay = (duk_get_top(ctx) >= 2) ? duk_get_int(ctx, 1) : 0;
    if (delay < 0) delay = 0;

    JsTimer *tm = (JsTimer *)calloc(1, sizeof(*tm));
    if (!tm) { duk_push_int(ctx, 0); return 1; }
    tm->thread = t;
    tm->handle = ++t->next_timer;
    tm->interval_ms = delay < 10 ? 10 : delay;
    tm->repeating = repeating;
    tm->next = t->timers;
    t->timers = tm;

    duk_get_global_string(ctx, HK_TIMERS);
    duk_dup(ctx, 0);
    duk_put_prop_index(ctx, -2, (duk_uarridx_t)tm->handle);
    duk_pop(ctx);

    guit->misc->schedule(delay, _timer_cb, tm);
    duk_push_int(ctx, (duk_int_t)tm->handle);
    return 1;
}

static duk_ret_t _win_set_timeout(duk_context *ctx)  { return _schedule_timer(ctx, false); }
static duk_ret_t _win_set_interval(duk_context *ctx) { return _schedule_timer(ctx, true); }

static duk_ret_t _win_clear_timer(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t) return 0;
    size_t h = (size_t)duk_get_int(ctx, 0);
    for (JsTimer *tm = t->timers; tm; tm = tm->next) {
        if (tm->handle == h) {
            tm->cancelled = true;
            if (guit && guit->misc && guit->misc->schedule && !tm->running) {
                guit->misc->schedule(-1, _timer_cb, tm);
            }
            break;
        }
    }
    return 0;
}

static duk_ret_t _loc_get_href(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (t && t->htmlc && t->htmlc->base_url) duk_push_string(ctx, nsurl_access(t->htmlc->base_url));
    else duk_push_string(ctx, "");
    return 1;
}

static duk_ret_t _loc_set_href(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (!t || !t->bw) return 0;
    const char *raw = duk_safe_to_string(ctx, 0);
    if (!raw || !raw[0]) return 0;
    nsurl *url = NULL;
    if (t->htmlc && t->htmlc->base_url) {
        if (nsurl_join(t->htmlc->base_url, raw, &url) == NSERROR_OK && url) {
            browser_window_navigate(t->bw, url, NULL, BW_NAVIGATE_HISTORY, NULL, NULL, NULL);
            nsurl_unref(url);
        }
    } else if (nsurl_create(raw, &url) == NSERROR_OK && url) {
        browser_window_navigate(t->bw, url, NULL, BW_NAVIGATE_HISTORY, NULL, NULL, NULL);
        nsurl_unref(url);
    }
    return 0;
}

static duk_ret_t _loc_reload(duk_context *ctx) {
    jsthread *t = _get_thread(ctx);
    if (t && t->bw) browser_window_reload(t->bw, false);
    return 0;
}

static duk_ret_t _win_inner_w(duk_context *ctx) { int w = 746; hackos_ns_get_view_size(&w, NULL); duk_push_int(ctx, w); return 1; }
static duk_ret_t _win_inner_h(duk_context *ctx) { int h = 466; hackos_ns_get_view_size(NULL, &h); duk_push_int(ctx, h); return 1; }

/* --- Minimal XMLHttpRequest backed by g_os->http_request --- */
static duk_ret_t _xhr_open(duk_context *ctx) {
    duk_push_this(ctx);
    duk_dup(ctx, 0); duk_put_prop_string(ctx, -2, HK_XHR_METHOD);
    duk_dup(ctx, 1); duk_put_prop_string(ctx, -2, HK_XHR_URL);
    duk_push_int(ctx, 1); duk_put_prop_string(ctx, -2, "readyState");
    duk_pop(ctx);
    return 0;
}

static duk_ret_t _xhr_set_hdr(duk_context *ctx) {
    (void)ctx;
    return 0;
}

static duk_ret_t _xhr_send(duk_context *ctx) {
    duk_push_this(ctx);
    duk_get_prop_string(ctx, -1, HK_XHR_URL);
    const char *raw_url = duk_safe_to_string(ctx, -1);
    duk_pop(ctx);
    duk_get_prop_string(ctx, -1, HK_XHR_METHOD);
    const char *method = duk_safe_to_string(ctx, -1);
    duk_pop(ctx);

    if (!g_os || g_os->count < 53u || !g_os->http_request || !raw_url || !raw_url[0]) {
        duk_push_int(ctx, 0); duk_put_prop_string(ctx, -2, "status");
        duk_push_string(ctx, ""); duk_put_prop_string(ctx, -2, "responseText");
        duk_push_int(ctx, 4); duk_put_prop_string(ctx, -2, "readyState");
        duk_pop(ctx);
        return 0;
    }

    jsthread *t = _get_thread(ctx);
    nsurl *joined = NULL;
    const char *url = raw_url;
    if (t && t->htmlc && t->htmlc->base_url && !strstr(raw_url, "://")) {
        if (nsurl_join(t->htmlc->base_url, raw_url, &joined) == NSERROR_OK && joined) {
            url = nsurl_access(joined);
        }
    }

    uint32_t cap = 65536u;
    uint8_t *buf = (uint8_t *)malloc(cap);
    if (buf) {
        HackHttpReq req;
        HackHttpResp resp;
        memset(&req, 0, sizeof(req));
        memset(&resp, 0, sizeof(resp));
        req.method = (method && method[0]) ? method : "GET";
        req.url = url;
        req.flags = HTTP_F_NO_PROGRESS;
        if (duk_get_top(ctx) > 0 && duk_is_string(ctx, 0)) {
            duk_size_t blen = 0;
            const char *b = duk_get_lstring(ctx, 0, &blen);
            req.req_body = b;
            req.req_body_len = (uint32_t)blen;
        }
        resp.body_buf = buf;
        resp.body_cap = cap;
        int rc = g_os->http_request(&req, &resp);
        duk_push_int(ctx, rc >= 0 ? resp.status : 0);
        duk_put_prop_string(ctx, -2, "status");
        duk_push_lstring(ctx, (const char *)buf, rc >= 0 ? (duk_size_t)resp.body_len : 0);
        duk_put_prop_string(ctx, -2, "responseText");
        free(buf);
    }
    if (joined) nsurl_unref(joined);

    duk_push_int(ctx, 4);
    duk_put_prop_string(ctx, -2, "readyState");

    duk_get_prop_string(ctx, -1, "onreadystatechange");
    if (duk_is_function(ctx, -1)) {
        duk_dup(ctx, -2);
        (void)duk_pcall_method(ctx, 0);
    }
    duk_pop(ctx);

    duk_get_prop_string(ctx, -1, "onload");
    if (duk_is_function(ctx, -1)) {
        duk_dup(ctx, -2);
        (void)duk_pcall_method(ctx, 0);
    }
    duk_pop_2(ctx);
    return 0;
}

static duk_ret_t _xhr_ctor(duk_context *ctx) {
    duk_push_this(ctx);
    duk_push_int(ctx, 0); duk_put_prop_string(ctx, -2, "readyState");
    duk_push_int(ctx, 0); duk_put_prop_string(ctx, -2, "status");
    duk_push_string(ctx, ""); duk_put_prop_string(ctx, -2, "responseText");
    duk_push_c_function(ctx, _xhr_open, 5);    duk_put_prop_string(ctx, -2, "open");
    duk_push_c_function(ctx, _xhr_set_hdr, 2); duk_put_prop_string(ctx, -2, "setRequestHeader");
    duk_push_c_function(ctx, _xhr_send, 1);    duk_put_prop_string(ctx, -2, "send");
    return 0;
}

/* --- Event invocation --- */
static void _invoke_event_on_node(jsthread *t, dom_node *target, const char *type) {
    if (!t || !target || !type || t->closed || t->pending_destroy) return;
    duk_context *ctx = t->ctx;
    _enter_thread(t);
    _reset_exec_start(t);

    duk_idx_t saved_top = duk_get_top(ctx);
    _push_node(ctx, target);
    duk_idx_t el_idx = duk_get_top(ctx) - 1;

    /* Create lightweight event object */
    duk_push_object(ctx);
    duk_push_string(ctx, type); duk_put_prop_string(ctx, -2, "type");
    duk_dup(ctx, el_idx);       duk_put_prop_string(ctx, -2, "target");
    duk_dup(ctx, el_idx);       duk_put_prop_string(ctx, -2, "currentTarget");
    duk_push_boolean(ctx, 1);   duk_put_prop_string(ctx, -2, "bubbles");
    duk_push_boolean(ctx, 1);   duk_put_prop_string(ctx, -2, "cancelable");
    duk_push_boolean(ctx, 0);   duk_put_prop_string(ctx, -2, "defaultPrevented");
    duk_idx_t ev_idx = duk_get_top(ctx) - 1;

    /* 1. addEventListener callbacks */
    duk_get_prop_string(ctx, el_idx, HK_LISTENERS);
    if (duk_is_object(ctx, -1)) {
        duk_get_prop_string(ctx, -1, type);
        if (duk_is_array(ctx, -1)) {
            duk_uarridx_t len = (duk_uarridx_t)duk_get_length(ctx, -1);
            for (duk_uarridx_t i = 0; i < len; i++) {
                duk_get_prop_index(ctx, -1, i);
                if (duk_is_function(ctx, -1)) {
                    duk_dup(ctx, el_idx);
                    duk_dup(ctx, ev_idx);
                    if (duk_pcall_method(ctx, 1) != DUK_EXEC_SUCCESS) {
                        _set_last_error(duk_safe_to_string(ctx, -1));
                    }
                }
                duk_pop(ctx);
            }
        }
        duk_pop(ctx);
    }
    duk_pop(ctx);

    /* 2. el.on<type> JS property handler */
    char onname[64];
    snprintf(onname, sizeof(onname), "on%s", type);
    duk_get_prop_string(ctx, el_idx, onname);
    if (duk_is_function(ctx, -1)) {
        duk_dup(ctx, el_idx);
        duk_dup(ctx, ev_idx);
        if (duk_pcall_method(ctx, 1) != DUK_EXEC_SUCCESS) {
            _set_last_error(duk_safe_to_string(ctx, -1));
        }
    }
    duk_pop(ctx);

    /* 3. Inline HTML on<type> attribute */
    dom_node_type nt = DOM_ELEMENT_NODE;
    if (dom_node_get_node_type(target, &nt) == DOM_NO_ERR && nt == DOM_ELEMENT_NODE) {
        dom_string *dan = NULL, *dval = NULL;
        if (dom_string_create((const uint8_t *)onname, strlen(onname), &dan) == DOM_NO_ERR && dan) {
            dom_element_get_attribute((dom_element *)target, dan, &dval);
            dom_string_unref(dan);
            if (dval) {
                size_t slen = dom_string_byte_length(dval);
                const char *src = dom_string_data(dval);
                if (slen > 0) {
                    char *wrapped = (char *)malloc(slen + 48);
                    if (wrapped) {
                        snprintf(wrapped, slen + 48, "(function(event){%.*s})", (int)slen, src);
                        if (duk_peval_string(ctx, wrapped) == DUK_EXEC_SUCCESS && duk_is_function(ctx, -1)) {
                            duk_dup(ctx, el_idx);
                            duk_dup(ctx, ev_idx);
                            if (duk_pcall_method(ctx, 1) != DUK_EXEC_SUCCESS) {
                                _set_last_error(duk_safe_to_string(ctx, -1));
                            }
                        } else {
                            _set_last_error(duk_safe_to_string(ctx, -1));
                        }
                        duk_pop(ctx);
                        free(wrapped);
                    }
                }
                dom_string_unref(dval);
            }
        }
    }

    duk_set_top(ctx, saved_top);
    _clear_exec_start(t);
    _sync_after_dom_mutation(t);
    _leave_thread(t);
}

static void _dom_event_handler_cb(dom_event *evt, void *pw) {
    JsDomListener *rec = (JsDomListener *)pw;
    if (!rec || !rec->thread || rec->thread->closed || rec->thread->pending_destroy) return;
    dom_string *type = NULL;
    if (dom_event_get_type(evt, &type) != DOM_NO_ERR || !type) return;
    char tbuf[64];
    size_t tl = dom_string_byte_length(type);
    if (tl >= sizeof(tbuf)) tl = sizeof(tbuf) - 1;
    memcpy(tbuf, dom_string_data(type), tl);
    tbuf[tl] = '\0';
    dom_string_unref(type);

    dom_event_target *tgt = NULL;
    dom_event_get_current_target(evt, &tgt);
    dom_node *node = tgt ? (dom_node *)tgt : rec->node;
    _invoke_event_on_node(rec->thread, node, tbuf);
    if (tgt) dom_node_unref(tgt);
}

static void _ensure_listener_registered(jsthread *t, dom_node *node, dom_string *type) {
    if (!t || !node || !type) return;
    for (JsDomListener *r = t->listeners; r; r = r->next) {
        if (r->node == node && dom_string_isequal(r->type, type)) return;
    }
    JsDomListener *rec = (JsDomListener *)calloc(1, sizeof(*rec));
    if (!rec) return;
    rec->thread = t;
    rec->node = dom_node_ref(node);
    rec->type = dom_string_ref(type);
    if (dom_event_listener_create(_dom_event_handler_cb, rec, &rec->listener) != DOM_NO_ERR) {
        dom_string_unref(rec->type);
        dom_node_unref(rec->node);
        free(rec);
        return;
    }
    dom_event_target_add_event_listener((dom_event_target *)node, rec->type, rec->listener, false);
    rec->next = t->listeners;
    t->listeners = rec;
}

/* --- Public javascript/js.h interface --- */
void js_initialise(void) {
    javascript_init();
}

void js_finalise(void) {
}

nserror js_newheap(int timeout, jsheap **heap) {
    if (!heap) return NSERROR_BAD_PARAMETER;
    jsheap *h = (jsheap *)calloc(1, sizeof(*h));
    if (!h) return NSERROR_NOMEM;
    uint64_t tmo = (timeout > 0 ? (uint64_t)timeout : 2u) * 1000u;
    if (tmo > 2000u) tmo = 2000u;
    h->timeout_ms = tmo;
    h->ctx = duk_create_heap(NULL, NULL, NULL, h, _duk_fatal);
    if (!h->ctx) {
        free(h);
        return NSERROR_NOMEM;
    }
    duk_push_array(h->ctx);
    duk_put_global_string(h->ctx, HK_THREADS);
    *heap = h;
    return NSERROR_OK;
}

static void _duk_destroyheap_now(jsheap *heap) {
    if (!heap) return;
    if (heap->ctx) {
        duk_destroy_heap(heap->ctx);
        heap->ctx = NULL;
    }
    free(heap);
}

void js_destroyheap(jsheap *heap) {
    if (!heap) return;
    heap->pending_destroy = true;
    if (heap->live_threads == 0) {
        _duk_destroyheap_now(heap);
    }
}

nserror js_newthread(jsheap *heap, void *win_priv, void *doc_priv, jsthread **thread) {
    if (!heap || !thread || heap->pending_destroy) return NSERROR_BAD_PARAMETER;
    jsthread *t = (jsthread *)calloc(1, sizeof(*t));
    if (!t) return NSERROR_NOMEM;

    t->heap = heap;
    t->bw = (struct browser_window *)win_priv;
    t->htmlc = (struct html_content *)doc_priv;

    duk_get_global_string(heap->ctx, HK_THREADS);
    duk_push_thread_new_globalenv(heap->ctx);
    t->ctx = duk_require_context(heap->ctx, -1);
    t->thread_idx = heap->next_thread++;
    duk_put_prop_index(heap->ctx, -2, t->thread_idx);
    duk_pop(heap->ctx);
    heap->live_threads++;

    duk_context *ctx = t->ctx;

    /* Hidden state tables */
    duk_push_pointer(ctx, t);       duk_put_global_string(ctx, HK_JS_THREAD);
    duk_push_object(ctx);           duk_put_global_string(ctx, HK_NODES);
    duk_push_object(ctx);           duk_put_global_string(ctx, HK_TIMERS);

    /* Global window aliases & helpers */
    duk_push_global_object(ctx);
    duk_idx_t g = duk_get_top(ctx) - 1;
    duk_dup(ctx, g); duk_put_prop_string(ctx, g, "window");
    duk_dup(ctx, g); duk_put_prop_string(ctx, g, "self");
    duk_dup(ctx, g); duk_put_prop_string(ctx, g, "top");
    duk_dup(ctx, g); duk_put_prop_string(ctx, g, "parent");
    duk_dup(ctx, g); duk_put_prop_string(ctx, g, "globalThis");

    duk_push_c_function(ctx, _win_alert, 1);        duk_put_prop_string(ctx, g, "alert");
    duk_push_c_function(ctx, _win_confirm, 1);      duk_put_prop_string(ctx, g, "confirm");
    duk_push_c_function(ctx, _win_prompt, 2);       duk_put_prop_string(ctx, g, "prompt");
    duk_push_c_function(ctx, _win_set_timeout, 2);  duk_put_prop_string(ctx, g, "setTimeout");
    duk_push_c_function(ctx, _win_set_interval, 2); duk_put_prop_string(ctx, g, "setInterval");
    duk_push_c_function(ctx, _win_clear_timer, 1);  duk_put_prop_string(ctx, g, "clearTimeout");
    duk_push_c_function(ctx, _win_clear_timer, 1);  duk_put_prop_string(ctx, g, "clearInterval");
    duk_push_c_function(ctx, _xhr_ctor, 0);         duk_put_prop_string(ctx, g, "XMLHttpRequest");
    _def_prop(ctx, g, "innerWidth", _win_inner_w, NULL);
    _def_prop(ctx, g, "innerHeight", _win_inner_h, NULL);

    /* console */
    duk_push_object(ctx);
    duk_push_c_function(ctx, _console_log, DUK_VARARGS);
    duk_dup(ctx, -1); duk_put_prop_string(ctx, -3, "log");
    duk_dup(ctx, -1); duk_put_prop_string(ctx, -3, "info");
    duk_dup(ctx, -1); duk_put_prop_string(ctx, -3, "warn");
    duk_dup(ctx, -1); duk_put_prop_string(ctx, -3, "error");
    duk_put_prop_string(ctx, -2, "debug");
    duk_put_prop_string(ctx, g, "console");

    /* location */
    duk_push_object(ctx);
    _def_prop(ctx, -1, "href", _loc_get_href, _loc_set_href);
    duk_push_c_function(ctx, _loc_set_href, 1); duk_put_prop_string(ctx, -2, "assign");
    duk_push_c_function(ctx, _loc_set_href, 1); duk_put_prop_string(ctx, -2, "replace");
    duk_push_c_function(ctx, _loc_reload, 0);   duk_put_prop_string(ctx, -2, "reload");
    duk_put_prop_string(ctx, g, "location");

    /* navigator */
    duk_push_object(ctx);
    duk_push_string(ctx, "Mozilla/5.0 (HackOS 95) NetSurf/3.11"); duk_put_prop_string(ctx, -2, "userAgent");
    duk_push_string(ctx, "NetSurf"); duk_put_prop_string(ctx, -2, "appName");
    duk_push_string(ctx, "HackOS 95"); duk_put_prop_string(ctx, -2, "platform");
    duk_push_string(ctx, "en-US"); duk_put_prop_string(ctx, -2, "language");
    duk_push_boolean(ctx, 1); duk_put_prop_string(ctx, -2, "cookieEnabled");
    duk_push_boolean(ctx, 1); duk_put_prop_string(ctx, -2, "onLine");
    duk_put_prop_string(ctx, g, "navigator");

    /* screen */
    duk_push_object(ctx);
    duk_push_int(ctx, 1024); duk_put_prop_string(ctx, -2, "width");
    duk_push_int(ctx, 768);  duk_put_prop_string(ctx, -2, "height");
    duk_push_int(ctx, 32);   duk_put_prop_string(ctx, -2, "colorDepth");
    duk_put_prop_string(ctx, g, "screen");

    /* document */
    duk_push_object(ctx);
    if (t->htmlc && t->htmlc->document) {
        dom_node_ref((dom_node *)t->htmlc->document);
        duk_push_pointer(ctx, t->htmlc->document);
        duk_put_prop_string(ctx, -2, HK_NODE_PTR);
        duk_push_c_function(ctx, _node_finalizer, 1);
        duk_set_finalizer(ctx, -2);
    }
    _def_prop(ctx, -1, "title", _doc_get_title, _doc_set_title);
    _def_prop(ctx, -1, "body", _doc_get_body, NULL);
    _def_prop(ctx, -1, "head", _doc_get_head, NULL);
    _def_prop(ctx, -1, "documentElement", _doc_get_docel, NULL);
    _def_prop(ctx, -1, "cookie", _doc_get_cookie, _doc_set_cookie);
    _def_prop(ctx, -1, "readyState", _doc_get_ready_state, NULL);
    _def_prop(ctx, -1, "URL", _doc_get_url, NULL);
    duk_push_c_function(ctx, _doc_get_element_by_id, 1); duk_put_prop_string(ctx, -2, "getElementById");
    duk_push_c_function(ctx, _el_get_by_tag, 1);         duk_put_prop_string(ctx, -2, "getElementsByTagName");
    duk_push_c_function(ctx, _el_get_by_class, 1);       duk_put_prop_string(ctx, -2, "getElementsByClassName");
    duk_push_c_function(ctx, _el_query_selector, 1);     duk_put_prop_string(ctx, -2, "querySelector");
    duk_push_c_function(ctx, _el_query_selector_all, 1); duk_put_prop_string(ctx, -2, "querySelectorAll");
    duk_push_c_function(ctx, _doc_create_element, 1);    duk_put_prop_string(ctx, -2, "createElement");
    duk_push_c_function(ctx, _doc_create_text, 1);       duk_put_prop_string(ctx, -2, "createTextNode");
    duk_push_c_function(ctx, _doc_write, DUK_VARARGS);   duk_put_prop_string(ctx, -2, "write");
    duk_push_c_function(ctx, _doc_writeln, DUK_VARARGS); duk_put_prop_string(ctx, -2, "writeln");
    duk_push_c_function(ctx, _el_add_event_listener, 3); duk_put_prop_string(ctx, -2, "addEventListener");
    duk_put_prop_string(ctx, g, "document");

    /* Lightweight localStorage & sessionStorage */
    (void)duk_peval_string(ctx,
        "function __mkStore(){var d={};return {"
        "getItem:function(k){return Object.prototype.hasOwnProperty.call(d,k)?d[k]:null;},"
        "setItem:function(k,v){d[String(k)]=String(v);},"
        "removeItem:function(k){delete d[String(k)];},"
        "clear:function(){d={};},"
        "get length(){return Object.keys(d).length;},"
        "key:function(i){var ks=Object.keys(d);return i<ks.length?ks[i]:null;}};}"
        "window.localStorage=__mkStore();window.sessionStorage=__mkStore();"
        "window.addEventListener=function(){};window.removeEventListener=function(){};"
        "window.scrollTo=function(){};window.requestAnimationFrame=function(f){return setTimeout(f,16);};"
        "window.cancelAnimationFrame=clearTimeout;"
        "window.fetch=function(url,opts){"
        "var o=opts||{};var m=o.method||'GET';var x=new XMLHttpRequest();"
        "var resp=null;var err=null;"
        "try{x.open(m,String(url),false);if(o.headers){for(var k in o.headers){if(Object.prototype.hasOwnProperty.call(o.headers,k))x.setRequestHeader(k,o.headers[k]);}}"
        "x.send(o.body||null);"
        "resp={ok:(x.status>=200&&x.status<300),status:x.status,statusText:x.statusText||'OK',"
        "text:function(){return {then:function(f){return f(x.responseText||'');},catch:function(){return this;}};},"
        "json:function(){return {then:function(f){try{return f(JSON.parse(x.responseText||'null'));}catch(e){return {then:function(){return this;},catch:function(cf){return cf(e);}};}}};}};"
        "}catch(e){err=e;}"
        "var p={then:function(ok,bad){if(err){if(bad)bad(err);return p;}try{var r=ok?ok(resp):resp;return (r&&typeof r.then==='function')?r:p;}catch(e){err=e;if(bad)bad(e);return p;}},"
        "catch:function(bad){if(err&&bad)bad(err);return p;}};return p;};");
    duk_pop(ctx);

    duk_pop(ctx); /* pop global */
    *thread = t;
    return NSERROR_OK;
}

nserror js_closethread(jsthread *thread) {
    if (!thread) return NSERROR_OK;
    thread->closed = true;
    JsTimer *tm = thread->timers;
    while (tm) {
        JsTimer *next = tm->next;
        tm->cancelled = true;
        if (!tm->running && guit && guit->misc && guit->misc->schedule) {
            guit->misc->schedule(-1, _timer_cb, tm);
            free(tm);
        }
        tm = next;
    }
    thread->timers = NULL;
    return NSERROR_OK;
}

static void _duk_destroythread_now(jsthread *thread) {
    if (!thread) return;
    if (thread->bw && thread->bw == g_js_relayout_bw) {
        g_js_relayout_pending = false;
        g_js_relayout_bw = NULL;
    }
    jsheap *heap = thread->heap;
    (void)js_closethread(thread);

    /* Unregister & unref all DOM event listeners */
    JsDomListener *lr = thread->listeners;
    while (lr) {
        JsDomListener *next = lr->next;
        if (lr->node && lr->type && lr->listener) {
            dom_event_target_remove_event_listener((dom_event_target *)lr->node, lr->type, lr->listener, false);
        }
        if (lr->listener) dom_event_listener_unref(lr->listener);
        if (lr->type) dom_string_unref(lr->type);
        if (lr->node) dom_node_unref(lr->node);
        free(lr);
        lr = next;
    }
    thread->listeners = NULL;

    /* Drop thread from heap registry and force GC so node finalizers unref libdom nodes */
    if (heap && heap->ctx) {
        duk_get_global_string(heap->ctx, HK_THREADS);
        duk_del_prop_index(heap->ctx, -1, thread->thread_idx);
        duk_pop(heap->ctx);
        duk_gc(heap->ctx, 0);
        duk_gc(heap->ctx, DUK_GC_COMPACT);
        if (heap->live_threads > 0) heap->live_threads--;
    }

    free(thread);
    if (heap && heap->pending_destroy && heap->live_threads == 0) {
        _duk_destroyheap_now(heap);
    }
}

void js_destroythread(jsthread *thread) {
    if (!thread) return;
    thread->pending_destroy = true;
    if (thread->in_use == 0) {
        _duk_destroythread_now(thread);
    }
}

bool js_exec(jsthread *thread, const uint8_t *txt, size_t txtlen, const char *name) {
    if (!thread || !txt || txtlen == 0 || thread->closed || thread->pending_destroy) return false;
    duk_context *ctx = thread->ctx;
    bool ret = false;

    _enter_thread(thread);
    duk_idx_t saved_top = duk_get_top(ctx);
    _reset_exec_start(thread);

    duk_push_string(ctx, name ? name : "?inline?");
    if (duk_pcompile_lstring_filename(ctx, DUK_COMPILE_EVAL, (const char *)txt, txtlen) != 0) {
        _set_last_error(duk_safe_to_string(ctx, -1));
        goto out;
    }
    if (duk_pcall(ctx, 0) != DUK_EXEC_SUCCESS) {
        _set_last_error(duk_safe_to_string(ctx, -1));
        goto out;
    }
    ret = true;

out:
    duk_set_top(ctx, saved_top);
    _clear_exec_start(thread);
    _leave_thread(thread);
    return ret;
}

bool js_fire_event(jsthread *thread, const char *type, struct dom_document *doc, struct dom_node *target) {
    (void)doc;
    if (!thread || !type || !target) return false;
    _invoke_event_on_node(thread, target, type);
    return true;
}

bool js_dom_event_add_listener(jsthread *thread, struct dom_document *document,
                               struct dom_node *node, struct dom_string *event_type_dom,
                               void *js_funcval) {
    (void)document; (void)js_funcval;
    if (!thread || !node || !event_type_dom) return false;
    _ensure_listener_registered(thread, node, event_type_dom);
    return true;
}

void js_handle_new_element(jsthread *thread, struct dom_element *node) {
    if (!thread || !node) return;
    static const char *const k_events[] = {
        "click", "change", "submit", "load", "input",
        "mousedown", "mouseup", "keydown", "keyup", "keypress",
        "focus", "blur", "mouseover", "mouseout", NULL
    };
    for (int i = 0; k_events[i]; i++) {
        char onname[32];
        snprintf(onname, sizeof(onname), "on%s", k_events[i]);
        dom_string *dan = NULL;
        bool has = false;
        if (dom_string_create((const uint8_t *)onname, strlen(onname), &dan) == DOM_NO_ERR && dan) {
            dom_element_has_attribute(node, dan, &has);
            dom_string_unref(dan);
        }
        if (has) {
            dom_string *dt = NULL;
            if (dom_string_create((const uint8_t *)k_events[i], strlen(k_events[i]), &dt) == DOM_NO_ERR && dt) {
                _ensure_listener_registered(thread, (dom_node *)node, dt);
                dom_string_unref(dt);
            }
        }
    }
}

void js_event_cleanup(jsthread *thread, struct dom_event *evt) {
    (void)thread;
    (void)evt;
}
