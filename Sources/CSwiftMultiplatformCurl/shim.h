// libcurl for SwiftMultiplatformHttp on Linux (libcurl4-openssl-dev). Swift can't call curl's variadic functions, so here are typed ones.
#include <curl/curl.h>

static inline CURLcode compose_setopt_long(CURL *c, CURLoption o, long v) { return curl_easy_setopt(c, o, v); }
static inline CURLcode compose_setopt_string(CURL *c, CURLoption o, const char *v) { return curl_easy_setopt(c, o, v); }
static inline CURLcode compose_setopt_pointer(CURL *c, CURLoption o, void *v) { return curl_easy_setopt(c, o, v); }
static inline CURLcode compose_setopt_data(CURL *c, CURLoption o, size_t (*f)(char *, size_t, size_t, void *)) { return curl_easy_setopt(c, o, f); }
static inline CURLcode compose_setopt_progress(CURL *c, int (*f)(void *, curl_off_t, curl_off_t, curl_off_t, curl_off_t)) { return curl_easy_setopt(c, CURLOPT_XFERINFOFUNCTION, f); }
// Seconds until the connection (and its TLS) was made and the request could go out; 0 before that.
static inline double compose_pretransfer(CURL *c) { double s = 0; curl_easy_getinfo(c, CURLINFO_PRETRANSFER_TIME, &s); return s; }
static inline CURLcode compose_status(CURL *c, long *status) { return curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, status); }
static inline int compose_socket(CURL *c) { curl_socket_t s = CURL_SOCKET_BAD; curl_easy_getinfo(c, CURLINFO_ACTIVESOCKET, &s); return (int)s; }
