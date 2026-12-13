#include <lql/lql.h>
#include <lql/version.h>

#include <stdio.h>
#include <string.h>

int main(void) {
  lql *ctx = NULL;
  lql_error error;
  const char *version;
  int mismatch;
  lql_error_init(&error);
  if (lql_new(&ctx, &error) != LQL_STATUS_OK) {
    return 1;
  }
  version = ctx->version(ctx);
  mismatch = strcmp(version, LQL_VERSION) != 0;
  if (mismatch) {
    fprintf(stderr, "SDK library version %s, expected %s\n", version,
            LQL_VERSION);
  }
  ctx->destroy(ctx);
  return mismatch;
}
