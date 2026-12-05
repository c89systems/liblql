#define _GNU_SOURCE
#include <features.h>

#ifdef __GLIBC__
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

static void configure_test_thread_stack(void) __attribute__((constructor));

static void configure_test_thread_stack(void) {
  pthread_attr_t attributes;
  size_t guard_size;

  if (getenv("LQL_TEST_THREAD_STACK") == NULL)
    return;
  if (pthread_getattr_default_np(&attributes) != 0 ||
      pthread_attr_getguardsize(&attributes, &guard_size) != 0 ||
      guard_size == 0u ||
      pthread_attr_setstacksize(&attributes, 128u * 1024u) != 0 ||
      pthread_setattr_default_np(&attributes) != 0 ||
      pthread_attr_destroy(&attributes) != 0) {
    fputs("Unable to set a guarded 128 KiB glibc test worker stack\n", stderr);
    abort();
  }
}
#endif
