#include <whisper.h>
#include <sandbox.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
// Deny the app's network access without restricting local microphone and UI services.
static inline int dictation_deny_network(char **error) {
    return sandbox_init("(version 1) (allow default) (deny network*)", 0, error);
}
static inline void dictation_free_sandbox_error(char *error) {
    sandbox_free_error(error);
}
#pragma clang diagnostic pop
