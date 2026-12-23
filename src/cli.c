// snoopdecrypt — command-line fallback for the SnoopDecrypt app.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "sd_engine.h"

#define SD_VERSION "1.0"

static int print_app(const char *app, void *ctx) {
    (void)ctx;
    char *bid = sd_plist_string(app, "CFBundleIdentifier");
    char *name = sd_plist_string(app, "CFBundleDisplayName");
    if (!name) name = sd_plist_string(app, "CFBundleName");
    char *ver = sd_plist_string(app, "CFBundleShortVersionString");
    printf("%-45s %-24s %s\n", bid ? bid : "?", name ? name : "?", ver ? ver : "?");
    free(bid); free(name); free(ver);
    return 0;
}

static void usage(void) {
    fprintf(stderr,
        "SnoopDecrypt " SD_VERSION " (command line)\n\n"
        "  snoopdecrypt list\n"
        "  snoopdecrypt info    <bundle-id | /path/App.app>\n"
        "  snoopdecrypt decrypt <bundle-id | /path/App.app> [-o DIR] [-0] [-k] [-v]\n\n"
        "  -o DIR  output folder (default " SD_DEFAULT_OUT ")\n"
        "  -0      no compression (faster)\n"
        "  -k      keep the unpacked work folder\n"
        "  -v      verbose\n");
}

int main(int argc, char **argv) {
    if (argc < 2) { usage(); return 1; }
    const char *cmd = argv[1];
    if (!strcmp(cmd, "list")) {
        printf("%-45s %-24s %s\n", "BUNDLE ID", "NAME", "VERSION");
        return sd_for_each_app(print_app, NULL) < 0 ? 1 : 0;
    }
    const char *target = NULL, *outdir = SD_DEFAULT_OUT;
    int level = 6, keep = 0;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "-o") && i + 1 < argc) outdir = argv[++i];
        else if (!strcmp(argv[i], "-0")) level = 0;
        else if (!strcmp(argv[i], "-k")) keep = 1;
        else if (!strcmp(argv[i], "-v")) sd_set_verbose(1);
        else if (argv[i][0] == '-') { usage(); return 1; }
        else target = argv[i];
    }
    if (!target) { usage(); return 1; }
    char *app = sd_resolve_app(target);
    if (!app) { fprintf(stderr, "app not found: %s\n", target); return 1; }
    int rc = 1;
    if (!strcmp(cmd, "info")) {
        SDStats st;
        printf("%s\n\n", app);
        rc = sd_info_app(app, &st);
        printf("\n%d Mach-O binaries\n", st.binaries);
    } else if (!strcmp(cmd, "decrypt")) {
        char ipa[4096];
        rc = sd_decrypt_app(app, outdir, level, keep, ipa, sizeof ipa, NULL);
    } else {
        usage();
    }
    free(app);
    return rc;
}
