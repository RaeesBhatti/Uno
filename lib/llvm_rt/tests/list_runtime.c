#include "ono_rt.h"

#include <assert.h>
#include <stdint.h>
#include <string.h>

int main(void) {
  OnoVal list = ono_v_list(NULL, 0);
  list = ono_list_append(ono_v_int(2), list);
  list = ono_list_prepend(ono_v_int(1), list);
  list = ono_list_append(ono_v_int(3), list);

  assert(ono_list_len(list) == 3);
  assert(ono_as_int(ono_list_get(list, 0)) == 1);
  assert(ono_as_int(ono_list_get(list, 1)) == 2);
  assert(ono_as_int(ono_list_get(list, 2)) == 3);

  OnoVal tail = ono_list_drop(list, 1);
  assert(ono_list_len(tail) == 2);
  assert(ono_as_int(ono_list_get(tail, 0)) == 2);
  assert(ono_as_int(ono_list_get(tail, 1)) == 3);
  assert(ono_as_int(ono_list_get(ono_list_reverse(tail), 0)) == 3);
  assert(ono_as_bool(ono_rt_eq(tail, ono_v_list(
      (OnoVal[]){ono_v_int(2), ono_v_int(3)}, 2))));

  OnoVal prepended_tail = ono_list_prepend(ono_v_int(1), tail);
  assert(ono_list_len(prepended_tail) == 3);
  assert(ono_as_int(ono_list_get(prepended_tail, 2)) == 3);
  OnoVal appended_tail = ono_list_append(ono_v_int(4), tail);
  assert(ono_list_len(appended_tail) == 3);
  assert(ono_as_int(ono_list_get(appended_tail, 2)) == 4);
  OnoVal prefix = ono_list_dropLast(tail);
  assert(ono_list_len(prefix) == 1);
  assert(ono_as_int(ono_list_get(prefix, 0)) == 2);

  /* These operations used to copy every prefix/tail and consume O(n^2). */
  OnoVal long_list = ono_v_list(NULL, 0);
  for (int64_t i = 0; i < 200000; i++) {
    long_list = ono_list_prepend(ono_v_int(i), long_list);
  }
  assert(ono_list_len(long_list) == 200000);
  assert(ono_as_int(ono_list_get(long_list, 0)) == 199999);
  assert(ono_as_int(ono_list_get(long_list, 199999)) == 0);
  for (int64_t i = 0; i < 200000; i++) {
    long_list = ono_list_drop(long_list, 1);
  }
  assert(ono_list_len(long_list) == 0);

  /* Compiler emitters build output with deeply left-associated `+`. */
  OnoVal text = ono_v_str("", 0);
  OnoVal x = ono_v_str("x", 1);
  for (int64_t i = 0; i < 200000; i++) {
    text = ono_string_concat(text, x);
  }
  assert(ono_string_len(text) == 200000);
  const char *flat = ono_as_cstr(text);
  assert(strlen(flat) == 200000);
  assert(flat[0] == 'x');
  assert(flat[199999] == 'x');
  OnoVal middle = ono_string_slice(text, ono_v_int(99990), ono_v_int(100010));
  assert(ono_string_len(middle) == 20);
  assert(strlen(ono_as_cstr(middle)) == 20);

  /* Option lifting must flatten fields/stages instead of nesting Some(Some). */
  const char *person_keys[] = {"name", "nickname"};
  OnoVal person_values[] = {
      ono_v_str("Ada", 3),
      ono_v_some(ono_v_str("A", 1)),
  };
  OnoVal person = ono_v_rec("Person", person_keys, person_values, 2);
  OnoVal optional_person = ono_v_some(person);
  OnoVal lifted_name = ono_optional_field(optional_person, "name");
  OnoVal lifted_nickname = ono_optional_field(optional_person, "nickname");
  assert(ono_option_is_some(lifted_name));
  assert(strcmp(ono_as_cstr(ono_option_unwrap(lifted_name)), "Ada") == 0);
  assert(ono_option_is_some(lifted_nickname));
  assert(strcmp(ono_as_cstr(ono_option_unwrap(lifted_nickname)), "A") == 0);
  assert(ono_optional_field(ono_v_none(), "name").tag == ONO_TAG_NONE);
  assert(ono_option_flatten(lifted_nickname).payload == lifted_nickname.payload);

  assert(strcmp(ono_as_cstr(ono_string_fromCodePoint(ono_v_int(0x1f600))),
                "\xF0\x9F\x98\x80") == 0);
  assert(ono_as_bool(ono_float_literalIsFinite(ono_v_str("1.5e2", 5))));
  assert(!ono_as_bool(ono_float_literalIsFinite(ono_v_str("1e309", 5))));
  assert(strcmp(ono_as_cstr(ono_float_toString(ono_v_float(0.1))), "0.1") == 0);
  assert(strcmp(ono_as_cstr(ono_float_toString(ono_v_float(-0.0))), "0") == 0);
  assert(strcmp(ono_as_cstr(ono_float_toString(ono_v_float(1e-6))),
                "0.000001") == 0);
  assert(strcmp(ono_as_cstr(ono_float_toString(ono_v_float(1e-7))),
                "1e-7") == 0);
  assert(strcmp(ono_as_cstr(ono_float_toString(ono_v_float(1e20))),
                "100000000000000000000") == 0);
  assert(strcmp(ono_as_cstr(ono_float_toString(ono_v_float(1e21))),
                "1e+21") == 0);
  assert(strcmp(ono_as_cstr(ono_float_toString(
                    ono_v_float(1.2345678901234567))),
                "1.2345678901234567") == 0);
  const char lsp_utf8[] = "a\xF0\x9F\x98\x80" "b\n\xC3\xA9" "x";
  OnoVal lsp_text = ono_v_str(lsp_utf8, (int64_t)(sizeof lsp_utf8 - 1));
  assert(ono_as_int(ono_string_utf16ColumnAtUtf8Offset(
      lsp_text, ono_v_int(5))) == 3);
  assert(ono_as_int(ono_string_utf8OffsetAtUtf16Position(
      lsp_text, ono_v_int(0), ono_v_int(2))) == 1);
  assert(ono_as_int(ono_string_utf8OffsetAtUtf16Position(
      lsp_text, ono_v_int(0), ono_v_int(3))) == 5);
  assert(ono_as_int(ono_string_utf8OffsetAtUtf16Position(
      lsp_text, ono_v_int(1), ono_v_int(1))) == 9);

  return 0;
}
