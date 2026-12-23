// SnoopDecrypt engine — shared by the app and the command-line fallback.
#ifndef SD_ENGINE_H
#define SD_ENGINE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SD_DEFAULT_OUT "/var/mobile/Documents/SnoopDecrypt"
#define SD_BUNDLE_ROOT "/var/containers/Bundle/Application"

enum { SD_PHASE_COPY = 0, SD_PHASE_DECRYPT = 1, SD_PHASE_PACK = 2 };

typedef struct {
    int binaries, decrypted, plain, failed, suspicious;
} SDStats;

// line includes a trailing newline. is_error: 1 for warnings/errors.
typedef void (*sd_log_fn)(void *ctx, int is_error, const char *line);
// total is 0 when unknown.
typedef void (*sd_progress_fn)(void *ctx, int phase, int done, int total);

void sd_set_callbacks(sd_log_fn log, sd_progress_fn progress, void *ctx);
void sd_set_verbose(int verbose);

// Decrypts the .app at app_path into outdir/<bundle>_<version>_decrypted.ipa.
// level: 0 = store, 1-9 = deflate. Returns 0 ok, 1 error, 2 finished with
// failed or suspicious binaries. The IPA path is written to ipa_out.
int sd_decrypt_app(const char *app_path, const char *outdir, int level, int keep,
                   char *ipa_out, size_t ipa_len, SDStats *stats);

// Logs every Mach-O in the bundle and its encryption state.
int sd_info_app(const char *app_path, SDStats *stats);

// Device only (returns NULL elsewhere). Caller frees.
char *sd_plist_string(const char *app_path, const char *key);
// Bundle ID or /path/App.app -> malloc'd absolute .app path, or NULL.
char *sd_resolve_app(const char *target);
// Calls fn for each installed App Store app; stop early by returning non-zero.
int sd_for_each_app(int (*fn)(const char *app_path, void *ctx), void *ctx);

#ifdef __cplusplus
}
#endif
#endif
