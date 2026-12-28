// The screen lock password, and whoever checks it with PAM. It lives here and not in Blood because
// there every text is copied and released without being erased. This page is not copied, does not go
// to disk or into a dump, and is zeroed as soon as it is used.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>

#include "wl.h"

enum { PAGE = 4096, MAX = 511, MAX_SERVICE = 255, MAX_PATH = 4096 };  // PAM does not accept answers of 512 or more
static _Alignas(PAGE) char secret[PAGE];
static size_t used;

static int32_t letters(void) {
    int32_t n = 0;
    for (size_t i = 0; i < used; i++) n += (secret[i] & 0xc0) != 0x80;
    return n;
}
// Appends what the last key wrote. Blood does not see the text.
int32_t bs_secret_type(void) {
    static int guarded;
    if (!guarded) {
        guarded = 1;
        mlock(secret, PAGE);
        madvise(secret, PAGE, MADV_DONTDUMP);
    }
    char *text = bs_shared_text();
    size_t n = strnlen(text, 64);
    if (n > 0 && (unsigned char)text[0] >= 32 && text[0] != 127 && used + n <= MAX) {
        memcpy(secret + used, text, n);
        used += n;
    }
    explicit_bzero(text, 64);
    return letters();
}
// Erases the last letter, or everything.
int32_t bs_secret_erase(int32_t all) {
    if (all) used = 0;
    else while (used > 0 && (secret[--used] & 0xc0) == 0x80) {}
    explicit_bzero(secret + used, PAGE - used);
    return letters();
}
// Sends the line and erases it, whether it went through or not.
int32_t bs_secret_send(int32_t fd) {
    secret[used] = '\n';
    int ok = write(fd, secret, used + 1) == (ssize_t)(used + 1);
    bs_secret_erase(1);
    return ok ? 0 : -1;
}

// --- PAM ---
// It is opened with dlopen: without a screen lock nobody loads it. These definitions are part of its ABI,
// which does not change, so building does not need its headers.
enum { PAM_SUCCESS = 0, PAM_AUTH_ERR = 7, PAM_CONV_ERR = 19 };
enum { PAM_PROMPT_ECHO_OFF = 1, PAM_PROMPT_ECHO_ON, PAM_ERROR_MSG, PAM_TEXT_INFO };
struct pam_message { int style; const char *text; };
struct pam_response { char *text; int unused; };
struct pam_conv { int (*talk)(int, const struct pam_message **, struct pam_response **, void *); void *data; };
static struct {
    int (*start)(const char *service, const char *user, const struct pam_conv *, void **);
    int (*start_confdir)(const char *service, const char *user, const struct pam_conv *, const char *confdir, void **);
    int (*authenticate)(void *, int);
    int (*account)(void *, int);
    const char *(*explain)(void *, int);
    int (*end)(void *, int);
} pam;

static void *pam_load(void) {
    memset(&pam, 0, sizeof pam);
    void *lib = dlopen("libpam.so.0", RTLD_NOW | RTLD_GLOBAL);
    if (!lib) return NULL;
    *(void **)&pam.start = dlsym(lib, "pam_start");
    // Not in older libpam: only needed when a config directory is supplied.
    *(void **)&pam.start_confdir = dlsym(lib, "pam_start_confdir");
    *(void **)&pam.authenticate = dlsym(lib, "pam_authenticate");
    *(void **)&pam.account = dlsym(lib, "pam_acct_mgmt");
    *(void **)&pam.explain = dlsym(lib, "pam_strerror");
    *(void **)&pam.end = dlsym(lib, "pam_end");
    if (pam.start && pam.authenticate && pam.account && pam.explain && pam.end) return lib;
    memset(&pam, 0, sizeof pam);
    dlclose(lib);
    return NULL;
}
// Whether a password can be checked. It has to be known before locking.
int32_t bs_auth_ready(void) {
    void *lib = pam_load();
    if (lib) dlclose(lib);
    return lib != NULL;
}
// Whether libpam has pam_start_confdir, needed when a config directory is given.
int32_t bs_auth_confdir_ready(void) {
    void *lib = pam_load();
    int ok = lib != NULL && pam.start_confdir != NULL;
    if (lib) dlclose(lib);
    return ok;
}

// Results of bs_auth_check. Keep in sync with engine/sys/native.blood.
enum {
    AUTH_OK = 0,
    AUTH_BAD_SERVICE = 1,
    AUTH_BAD_DIR = 2,
    AUTH_NO_DIR = 3,
    AUTH_DIR_MODE = 4,
    AUTH_NO_FILE = 5,
    AUTH_FILE_MODE = 6,
};

static int service_ok(const uint8_t *service, size_t len) {
    if (!service || len == 0 || len > MAX_SERVICE || memchr(service, 0, len)) return 0;
    if ((len == 1 && service[0] == '.') || (len == 2 && service[0] == '.' && service[1] == '.')) return 0;
    for (size_t i = 0; i < len; i++) {
        uint8_t c = service[i];
        int ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
        if (!ok) return 0;
    }
    return 1;
}

// Checks a PAM service name and optional config directory. With `svc` and `conf`, copies them as
// NUL-terminated strings for pam_start/pam_start_confdir. Linux-PAM lowercases service names before
// opening `<confdir>/<service>`, so the file and mode checks use the lowercased name too.
static int config_check(const uint8_t *service, size_t service_len, const uint8_t *dir, size_t dir_len, char *svc, size_t svc_cap, char *conf, size_t conf_cap) {
    if (!service_ok(service, service_len) || (svc && service_len >= svc_cap)) return AUTH_BAD_SERVICE;
    if (svc) {
        memcpy(svc, service, service_len);
        svc[service_len] = 0;
    }
    if (dir_len == 0) {
        if (conf) conf[0] = 0;
        return AUTH_OK;
    }
    if (!dir || !conf || dir_len >= conf_cap || dir_len >= MAX_PATH || memchr(dir, 0, dir_len) || dir[0] != '/') return AUTH_BAD_DIR;
    memcpy(conf, dir, dir_len);
    conf[dir_len] = 0;
    char path[MAX_PATH], lower[MAX_SERVICE + 1];
    struct stat st;
    if (stat(conf, &st) != 0 || !S_ISDIR(st.st_mode)) return AUTH_NO_DIR;
    if (st.st_mode & (S_IWGRP | S_IWOTH)) return AUTH_DIR_MODE;
    for (size_t i = 0; i < service_len; i++) {
        uint8_t c = service[i];
        lower[i] = (c >= 'A' && c <= 'Z') ? (char)(c + ('a' - 'A')) : (char)c;
    }
    lower[service_len] = 0;
    int n = snprintf(path, sizeof path, "%s/%s", conf, lower);
    if (n <= 0 || (size_t)n >= sizeof path) return AUTH_BAD_DIR;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || access(path, R_OK) != 0) return AUTH_NO_FILE;
    if (st.st_mode & (S_IWGRP | S_IWOTH)) return AUTH_FILE_MODE;
    return AUTH_OK;
}

// Whether a service name and optional config directory can be used, before locking.
int32_t bs_auth_check(const uint8_t *service, size_t service_len, const uint8_t *dir, size_t dir_len) {
    char conf[MAX_PATH];
    return config_check(service, service_len, dir, dir_len, NULL, 0, conf, sizeof conf);
}

static const char *config_error(int code) {
    switch (code) {
        case AUTH_BAD_SERVICE: return "invalid PAM service name";
        case AUTH_BAD_DIR: return "PAM config directory must be an absolute path";
        case AUTH_NO_DIR: return "PAM config directory does not exist or is not a directory";
        case AUTH_DIR_MODE: return "PAM config directory is writable by group or others";
        case AUTH_NO_FILE: return "PAM service file does not exist or cannot be read";
        case AUTH_FILE_MODE: return "PAM service file is writable by group or others";
        default: return "invalid PAM configuration";
    }
}

static int from_shell = -1, to_shell = -1, explained;

// A line in the same format as polkit-agent-helper-1. Visible non-ASCII bytes go in octal.
static void say(const char *head, const char *text) {
    char line[4096];
    size_t n = strlen(head);
    memcpy(line, head, n);
    line[n++] = ' ';
    for (const unsigned char *c = (const unsigned char *)text; *c && n < sizeof line - 5; c++) {
        if (*c >= 32 && *c < 127 && *c != '\\') { line[n++] = (char)*c; continue; }
        line[n++] = '\\';
        line[n++] = (char)('0' + (*c >> 6));
        line[n++] = (char)('0' + (*c >> 3 & 7));
        line[n++] = (char)('0' + (*c & 7));
    }
    line[n++] = '\n';
    if (write(to_shell, line, n) != (ssize_t)n) _exit(1);
}

// The next line, in memory that PAM frees. NULL if bloodshell is gone.
static char *answer(void) {
    char *line = calloc(1, MAX + 1);
    for (size_t n = 0; line;) {
        char c;
        ssize_t got = read(from_shell, &c, 1);
        if (got < 0 && errno == EINTR) continue;
        if (got == 1 && c == '\n') break;
        if (got == 1 && n < MAX) { line[n++] = c; continue; }
        explicit_bzero(line, MAX + 1);
        free(line);
        line = NULL;
    }
    return line;
}

static int converse(int count, const struct pam_message **ask, struct pam_response **out, void *data) {
    if (count <= 0 || count > 32) return PAM_CONV_ERR;
    struct pam_response *all = calloc((size_t)count, sizeof *all);
    int ok = all != NULL;
    for (int i = 0; ok && i < count; i++) {
        const char *text = ask[i]->text ? ask[i]->text : "";
        switch (ask[i]->style) {
            case PAM_PROMPT_ECHO_OFF: say("PAM_PROMPT_ECHO_OFF", text); break;
            case PAM_PROMPT_ECHO_ON: say("PAM_PROMPT_ECHO_ON", text); break;
            case PAM_ERROR_MSG: say("PAM_ERROR_MSG", text); explained = 1; continue;
            case PAM_TEXT_INFO: say("PAM_TEXT_INFO", text); continue;
            default: ok = 0; continue;
        }
        ok = (all[i].text = answer()) != NULL;
    }
    if (ok) { *out = all; return PAM_SUCCESS; }
    for (int i = 0; all && i < count; i++) if (all[i].text) { explicit_bzero(all[i].text, MAX + 1); free(all[i].text); }
    free(all);
    return PAM_CONV_ERR;
}

// The separate process that checks: it asks through its output, reads its input and ends. Returns its
// exit code: 0 if and only if PAM accepted the password.
int32_t bs_auth_run(const uint8_t *user, size_t user_len, const uint8_t *service, size_t service_len, const uint8_t *dir, size_t dir_len) {
    char name[256];
    if (!user || user_len == 0 || user_len >= sizeof name || memchr(user, 0, user_len)) return 1;
    memcpy(name, user, user_len);
    name[user_len] = 0;
    prctl(PR_SET_DUMPABLE, 0);  // no dumps and no ptrace: the password passes through here
    // The modules and whatever they start must not be able to write to the talk channel, or to the log.
    from_shell = fcntl(0, F_DUPFD_CLOEXEC, 3);
    to_shell = fcntl(1, F_DUPFD_CLOEXEC, 3);
    int null = open("/dev/null", O_RDWR | O_CLOEXEC);
    if (from_shell < 0 || to_shell < 0 || null < 0) return 1;
    for (int fd = 0; fd < 3; fd++) if (dup2(null, fd) < 0) return 1;

    char svc[MAX_SERVICE + 1], conf[MAX_PATH];
    int bad = config_check(service, service_len, dir, dir_len, svc, sizeof svc, conf, sizeof conf);
    if (bad) { say("PAM_ERROR_MSG", config_error(bad)); return 1; }

    struct pam_conv conv = {converse, NULL};
    void *h = NULL;
    if (!pam_load()) { say("PAM_ERROR_MSG", "libpam.so.0"); return 1; }
    if (dir_len > 0 && !pam.start_confdir) { say("PAM_ERROR_MSG", "libpam.so.0 has no pam_start_confdir"); return 1; }
    int rc = dir_len > 0 ? pam.start_confdir(svc, name, &conv, conf, &h) : pam.start(svc, name, &conv, &h);
    if (rc == PAM_SUCCESS) rc = pam.authenticate(h, 0);
    // This only resets the count of failed attempts. It decides nothing: the session was already open, and a
    // good but expired password must not lock the person out.
    if (rc == PAM_SUCCESS) pam.account(h, 0);
    else if (rc != PAM_AUTH_ERR && !explained) say("PAM_ERROR_MSG", pam.explain(h, rc));
    if (h) pam.end(h, rc);
    return rc != PAM_SUCCESS;
}
