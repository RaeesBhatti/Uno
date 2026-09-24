#ifndef UNO_TEST_JSON_DECIMAL_LOCALE_H
#define UNO_TEST_JSON_DECIMAL_LOCALE_H

#include <locale.h>
#include <stdint.h>

static inline int64_t uno_test_set_comma_numeric_locale(int64_t unused) {
  (void)unused;
  if (setlocale(LC_NUMERIC, "fr_FR.UTF-8")) return 1;
  if (setlocale(LC_NUMERIC, "de_DE.UTF-8")) return 1;
  return 0;
}

#endif
