#ifndef ONO_RT_H
#define ONO_RT_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct OnoVal { int64_t tag; int64_t payload; } OnoVal;
enum {
  ONO_TAG_UNIT = 0, ONO_TAG_INT = 1, ONO_TAG_BOOL = 2, ONO_TAG_STR = 3,
  ONO_TAG_NONE = 4, ONO_TAG_SOME = 5, ONO_TAG_OK = 6, ONO_TAG_ERR = 7,
  ONO_TAG_LIST = 8, ONO_TAG_ADT = 9, ONO_TAG_REC = 10, ONO_TAG_FN = 11,
  ONO_TAG_FLOAT = 12
};
OnoVal ono_v_unit(void);
OnoVal ono_v_int(int64_t n);
OnoVal ono_v_bool(bool b);
OnoVal ono_v_float(double d);
OnoVal ono_v_float_bits(int64_t bits);
OnoVal ono_v_float_from_str(const char *s, int64_t len);
double ono_as_float(OnoVal v);
OnoVal ono_v_str(const char *s, int64_t len);
OnoVal ono_v_none(void);
OnoVal ono_v_some(OnoVal inner);
OnoVal ono_v_ok(OnoVal inner);
OnoVal ono_v_err(OnoVal inner);
bool ono_option_is_some(OnoVal value);
OnoVal ono_option_unwrap(OnoVal value);
OnoVal ono_option_flatten(OnoVal value);
OnoVal ono_v_list(OnoVal *items, int64_t n);
OnoVal ono_v_adt0(const char *name);
OnoVal ono_v_adt1(const char *name, OnoVal a0);
OnoVal ono_v_rec(const char *name, const char **keys, OnoVal *vals, int64_t n);
/* First-class functions: code ptr + arity + env list (may be empty).
 * Code calling convention always receives env as first argument, then user args:
 *   arity 0: OnoVal (*)(OnoVal env)
 *   arity 1: OnoVal (*)(OnoVal env, OnoVal a0)
 *   arity 2: OnoVal (*)(OnoVal env, OnoVal a0, OnoVal a1)
 *   arity 3: OnoVal (*)(OnoVal env, OnoVal a0, OnoVal a1, OnoVal a2)
 */
OnoVal ono_v_fn(void *code, int64_t arity);
OnoVal ono_v_fn_env(void *code, int64_t arity, OnoVal env);
OnoVal ono_apply1(OnoVal fn, OnoVal a0);
OnoVal ono_apply2(OnoVal fn, OnoVal a0, OnoVal a1);
OnoVal ono_apply3(OnoVal fn, OnoVal a0, OnoVal a1, OnoVal a2);
int64_t ono_as_int(OnoVal v);
bool ono_as_bool(OnoVal v);
const char *ono_as_cstr(OnoVal v);
int64_t ono_string_len(OnoVal v);
/* OnoVal-level string/int shims (selfhost emit mangles ono_string_* / ono_int_*) */
OnoVal ono_string_length(OnoVal s);
OnoVal ono_string_utf16Length(OnoVal s);
OnoVal ono_string_utf8ByteLength(OnoVal s);
OnoVal ono_string_fromCodePoint(OnoVal codepoint);
OnoVal ono_string_utf16ColumnAtUtf8Offset(OnoVal text, OnoVal byte_offset);
OnoVal ono_string_utf8OffsetAtUtf16Position(OnoVal text, OnoVal line,
                                            OnoVal character);
OnoVal ono_string_slice(OnoVal s, OnoVal from, OnoVal to);
OnoVal ono_string_contains(OnoVal s, OnoVal substring);
OnoVal ono_string_compare(OnoVal a, OnoVal b);
OnoVal ono_string_concat(OnoVal a, OnoVal b);
OnoVal ono_string_add(OnoVal a, OnoVal b);
OnoVal ono_int_toString(OnoVal n);
OnoVal ono_int_fromString(OnoVal s);
OnoVal ono_float_toString(OnoVal value);
OnoVal ono_float_literalIsFinite(OnoVal text);
OnoVal ono_line_col(OnoVal source, OnoVal offset);
OnoVal ono_field(OnoVal base, const char *name);
OnoVal ono_optional_field(OnoVal option, const char *name);
OnoVal ono_index_get(OnoVal base, OnoVal key);
OnoVal ono_list_get(OnoVal list, int64_t i);
int64_t ono_list_len(OnoVal list);
OnoVal ono_list_prepend(OnoVal item, OnoVal onto);
OnoVal ono_list_append(OnoVal item, OnoVal onto);
OnoVal ono_list_drop(OnoVal list, int64_t n);
OnoVal ono_debug_list(OnoVal list);
OnoVal ono_list_head(OnoVal list);
OnoVal ono_list_tail(OnoVal list);
OnoVal ono_list_reverse(OnoVal list);
OnoVal ono_list_last(OnoVal list);
OnoVal ono_list_dropLast(OnoVal list);
OnoVal ono_list_find(OnoVal list, OnoVal item);
OnoVal ono_list_map(OnoVal list, OnoVal transform);
OnoVal ono_list_filter(OnoVal list, OnoVal predicate);
OnoVal ono_list_fold(OnoVal list, OnoVal from, OnoVal folder);
OnoVal ono_list_sort(OnoVal list, OnoVal compare);
OnoVal ono_result_map(OnoVal result, OnoVal transform);
OnoVal ono_result_mapErr(OnoVal result, OnoVal transform);
bool ono_is_tag(OnoVal v, const char *name);
OnoVal ono_tag_arg(OnoVal v, int64_t i);
OnoVal ono_rt_add(OnoVal a, OnoVal b);
OnoVal ono_rt_sub(OnoVal a, OnoVal b);
OnoVal ono_rt_mul(OnoVal a, OnoVal b);
OnoVal ono_rt_div(OnoVal a, OnoVal b);
OnoVal ono_rt_rem(OnoVal a, OnoVal b);
OnoVal ono_rt_eq(OnoVal a, OnoVal b);
OnoVal ono_rt_ne(OnoVal a, OnoVal b);
OnoVal ono_rt_lt(OnoVal a, OnoVal b);
OnoVal ono_rt_le(OnoVal a, OnoVal b);
OnoVal ono_rt_gt(OnoVal a, OnoVal b);
OnoVal ono_rt_ge(OnoVal a, OnoVal b);
OnoVal ono_rt_and(OnoVal a, OnoVal b);
OnoVal ono_rt_or(OnoVal a, OnoVal b);
OnoVal ono_rt_not(OnoVal a);
OnoVal ono_rt_neg(OnoVal a);
void ono_print(OnoVal v);
void ono_eprint(OnoVal v);
int ono_main_exit_code(OnoVal v);
void ono_panic(const char *msg) __attribute__((noreturn));
void ono_panic_match(OnoVal value) __attribute__((noreturn));
void ono_panic_val(OnoVal value) __attribute__((noreturn));
OnoVal ono_inspect(OnoVal value);
/* posix:* thin stubs used by selfhost */
OnoVal ono_posix_print(OnoVal msg);
OnoVal ono_posix_eprint(OnoVal msg);
/* Write without trailing newline (script stdout/stderr relay). */
OnoVal ono_posix_write(OnoVal msg);
OnoVal ono_posix_ewrite(OnoVal msg);
OnoVal ono_posix_read_text(OnoVal path);
OnoVal ono_posix_read_stdin(OnoVal unused);
/* Read one LSP framed message body (Content-Length). Err on EOF. */
OnoVal ono_posix_read_lsp_message(OnoVal unused);
OnoVal ono_posix_write_text(OnoVal path, OnoVal contents);
OnoVal ono_posix_read_bytes(OnoVal path);
OnoVal ono_posix_write_bytes(OnoVal path, OnoVal contents);
OnoVal ono_posix_exists(OnoVal path);
OnoVal ono_posix_path_from_string(OnoVal value);
OnoVal ono_posix_path_display(OnoVal path);
OnoVal ono_posix_path_join(OnoVal base, OnoVal child);
OnoVal ono_posix_path_current_directory(OnoVal unused);
OnoVal ono_posix_path_canonicalize(OnoVal path);
OnoVal ono_posix_fs_open_read(OnoVal path);
OnoVal ono_posix_fs_create_write(OnoVal path);
OnoVal ono_posix_fs_append_write(OnoVal path);
OnoVal ono_posix_fs_read(OnoVal file, OnoVal maximum_bytes);
OnoVal ono_posix_fs_write(OnoVal file, OnoVal contents);
OnoVal ono_posix_fs_close(OnoVal file);
OnoVal ono_posix_fs_read_bytes_bounded(OnoVal path, OnoVal maximum_bytes);
OnoVal ono_posix_fs_read_bytes_beneath(OnoVal root, OnoVal relative, OnoVal maximum_bytes);
OnoVal ono_posix_fs_read_bytes_range_beneath(OnoVal root, OnoVal relative, OnoVal offset, OnoVal maximum_bytes);
OnoVal ono_posix_fs_write_bytes_beneath(OnoVal root, OnoVal relative, OnoVal contents);
OnoVal ono_posix_fs_create_directory_beneath(OnoVal root, OnoVal relative);
OnoVal ono_posix_fs_remove_empty_directory_beneath(OnoVal root, OnoVal relative);
OnoVal ono_posix_fs_read_text_bounded(OnoVal path, OnoVal maximum_bytes);
OnoVal ono_posix_fs_into_read_stream(OnoVal file);
OnoVal ono_posix_fs_into_write_stream(OnoVal file);
OnoVal ono_posix_stream_pipe(OnoVal unused);
OnoVal ono_posix_stream_duplicate_read(OnoVal stream);
OnoVal ono_posix_stream_duplicate_write(OnoVal stream);
OnoVal ono_posix_stream_read(OnoVal stream, OnoVal maximum_bytes);
OnoVal ono_posix_stream_write(OnoVal stream, OnoVal contents);
OnoVal ono_posix_stream_close(OnoVal stream);
OnoVal ono_posix_stream_wait(OnoVal stream, OnoVal interest, OnoVal timeout);
OnoVal ono_posix_net_create(OnoVal capacity);
OnoVal ono_posix_net_listen(OnoVal reactor, OnoVal address, OnoVal backlog);
OnoVal ono_posix_net_connect(OnoVal reactor, OnoVal address);
OnoVal ono_posix_net_finish_connect(OnoVal reactor, OnoVal connection);
OnoVal ono_posix_net_wait(OnoVal reactor, OnoVal timeout);
OnoVal ono_posix_net_accept(OnoVal reactor, OnoVal listener);
OnoVal ono_posix_net_local_port(OnoVal reactor, OnoVal listener);
OnoVal ono_posix_net_read(OnoVal reactor, OnoVal connection, OnoVal maximum_bytes);
OnoVal ono_posix_net_write(OnoVal reactor, OnoVal connection, OnoVal contents);
OnoVal ono_posix_net_watch(OnoVal reactor, OnoVal connection, OnoVal interest);
OnoVal ono_posix_net_close_listener(OnoVal reactor, OnoVal listener);
OnoVal ono_posix_net_close_pending(OnoVal reactor, OnoVal connection);
OnoVal ono_posix_net_close_connection(OnoVal reactor, OnoVal connection);
OnoVal ono_posix_net_adopt_read(OnoVal reactor, OnoVal stream);
OnoVal ono_posix_net_adopt_write(OnoVal reactor, OnoVal stream);
OnoVal ono_posix_net_read_channel(OnoVal reactor, OnoVal channel, OnoVal maximum_bytes);
OnoVal ono_posix_net_write_channel(OnoVal reactor, OnoVal channel, OnoVal contents);
OnoVal ono_posix_net_watch_read_channel(OnoVal reactor, OnoVal channel, OnoVal active);
OnoVal ono_posix_net_watch_write_channel(OnoVal reactor, OnoVal channel, OnoVal active);
OnoVal ono_posix_net_close_read_channel(OnoVal reactor, OnoVal channel);
OnoVal ono_posix_net_close_write_channel(OnoVal reactor, OnoVal channel);
OnoVal ono_posix_net_close(OnoVal reactor);
OnoVal ono_posix_http_client_start(OnoVal reactor, OnoVal request);
OnoVal ono_posix_http_client_poll(OnoVal reactor, OnoVal task, OnoVal event);
OnoVal ono_posix_http_client_cancel(OnoVal reactor, OnoVal task);
OnoVal ono_posix_http_relay_start(OnoVal reactor, OnoVal connection, OnoVal request);
OnoVal ono_posix_http_relay_poll(OnoVal reactor, OnoVal task, OnoVal event);
OnoVal ono_posix_args(OnoVal unused);
void ono_set_argv(int argc, char **argv);
/* Grow stack / run entry on large stack. Returns process exit code. */
int ono_run_main(OnoVal (*entry)(void));
OnoVal ono_posix_env_get(OnoVal name);
OnoVal ono_posix_exit(OnoVal code);
OnoVal ono_posix_abort(OnoVal reason);
OnoVal ono_posix_process_run(OnoVal cmd, OnoVal args);
/* Like process_run, with the complete stdin payload supplied explicitly. */
OnoVal ono_posix_process_run_with_input(OnoVal cmd, OnoVal args, OnoVal input);
/* Like process_run but inherit stdin/stdout/stderr (for `ono run` / shebang). */
OnoVal ono_posix_process_run_inherit(OnoVal cmd, OnoVal args);
OnoVal ono_posix_process_run_bounded(OnoVal cmd, OnoVal args, OnoVal input,
                                      OnoVal timeout_milliseconds,
                                      OnoVal maximum_stdout_bytes,
                                      OnoVal maximum_stderr_bytes);
OnoVal ono_posix_process_program_search(OnoVal name);
OnoVal ono_posix_process_argument(OnoVal value);
OnoVal ono_posix_process_environment_variable(OnoVal name, OnoVal value);
OnoVal ono_posix_process_spawn(OnoVal request);
OnoVal ono_posix_process_wait(OnoVal process, OnoVal mode);
OnoVal ono_posix_process_signal(OnoVal process, OnoVal signal);
OnoVal ono_posix_process_detach(OnoVal process);
OnoVal ono_posix_terminal_spawn(OnoVal request);
OnoVal ono_posix_terminal_resize(OnoVal control, OnoVal columns, OnoVal rows);
OnoVal ono_posix_terminal_close_control(OnoVal control);
OnoVal ono_posix_process_run_request(OnoVal request);
OnoVal ono_posix_clock_unix_milliseconds(OnoVal unused);
OnoVal ono_posix_clock_monotonic_milliseconds(OnoVal unused);
OnoVal ono_posix_clock_sleep_milliseconds(OnoVal milliseconds);
OnoVal ono_date_now_ms(OnoVal unused);
OnoVal ono_date_parse(OnoVal input);
OnoVal ono_date_utc(OnoVal parts);
OnoVal ono_date_from_local(OnoVal parts);
OnoVal ono_date_get_full_year(OnoVal milliseconds);
OnoVal ono_date_get_month(OnoVal milliseconds);
OnoVal ono_date_get_date(OnoVal milliseconds);
OnoVal ono_date_get_day(OnoVal milliseconds);
OnoVal ono_date_get_hours(OnoVal milliseconds);
OnoVal ono_date_get_minutes(OnoVal milliseconds);
OnoVal ono_date_get_seconds(OnoVal milliseconds);
OnoVal ono_date_get_milliseconds(OnoVal milliseconds);
OnoVal ono_date_get_utc_full_year(OnoVal milliseconds);
OnoVal ono_date_get_utc_month(OnoVal milliseconds);
OnoVal ono_date_get_utc_date(OnoVal milliseconds);
OnoVal ono_date_get_utc_day(OnoVal milliseconds);
OnoVal ono_date_get_utc_hours(OnoVal milliseconds);
OnoVal ono_date_get_utc_minutes(OnoVal milliseconds);
OnoVal ono_date_get_utc_seconds(OnoVal milliseconds);
OnoVal ono_date_get_utc_milliseconds(OnoVal milliseconds);
OnoVal ono_date_get_timezone_offset(OnoVal milliseconds);
OnoVal ono_date_to_iso_string(OnoVal milliseconds);
OnoVal ono_date_to_utc_string(OnoVal milliseconds);
OnoVal ono_date_to_string(OnoVal milliseconds);
OnoVal ono_date_to_date_string(OnoVal milliseconds);
OnoVal ono_date_to_time_string(OnoVal milliseconds);
OnoVal ono_crypto_sha256(OnoVal input);
OnoVal ono_crypto_sha1(OnoVal input);
OnoVal ono_crypto_hmac_sha256(OnoVal key, OnoVal data);
OnoVal ono_crypto_pbkdf2_sha256(OnoVal password, OnoVal salt,
                                OnoVal iterations, OnoVal key_length);
OnoVal ono_crypto_random_bytes(OnoVal count);
OnoVal ono_crypto_encode_base64(OnoVal input);
OnoVal ono_crypto_decode_base64(OnoVal input);
OnoVal ono_crypto_xor(OnoVal left, OnoVal right);
OnoVal ono_crypto_aes_256_gcm_seal(OnoVal key, OnoVal nonce,
                                   OnoVal plaintext, OnoVal associated_data);
OnoVal ono_crypto_aes_256_gcm_open(OnoVal key, OnoVal nonce,
                                   OnoVal sealed, OnoVal associated_data);
OnoVal ono_crypto_verify_signature(OnoVal algorithm, OnoVal spki,
                                   OnoVal message, OnoVal signature);
OnoVal ono_crypto_secure_equal(OnoVal left, OnoVal right);
OnoVal ono_posix_random_bytes(OnoVal count);
/* Bytes / Dict / JSON runtime surface (no JS shims) */
OnoVal ono_bytes_empty(void);
OnoVal ono_bytes_from_utf8(OnoVal s);
OnoVal ono_bytes_to_utf8(OnoVal b);
OnoVal ono_bytes_length(OnoVal b);
OnoVal ono_bytes_concat(OnoVal a, OnoVal b);
OnoVal ono_bytes_concat_all(OnoVal chunks);
OnoVal ono_bytes_slice(OnoVal bytes, OnoVal from, OnoVal to);
OnoVal ono_bytes_index_of(OnoVal bytes, OnoVal needle, OnoVal from);
OnoVal ono_bytes_get(OnoVal bytes, OnoVal at);
OnoVal ono_bytes_from_int_list(OnoVal values);
OnoVal ono_bytes_to_int_list(OnoVal bytes);
OnoVal ono_bytes_u8(OnoVal value);
OnoVal ono_bytes_i32_be(OnoVal value);
OnoVal ono_bytes_i16_be(OnoVal value);
OnoVal ono_bytes_read_i32_be(OnoVal bytes, OnoVal at);
OnoVal ono_bytes_read_i16_be(OnoVal bytes, OnoVal at);
OnoVal ono_bytes_read_u8(OnoVal bytes, OnoVal at);
OnoVal ono_dict_empty(void);
OnoVal ono_dict_entry(OnoVal key, OnoVal value);
OnoVal ono_dict_from(OnoVal entries);
OnoVal ono_dict_insert(OnoVal d, OnoVal key, OnoVal val);
OnoVal ono_dict_remove(OnoVal d, OnoVal key);
OnoVal ono_dict_get(OnoVal d, OnoVal key);
OnoVal ono_dict_map(OnoVal d, OnoVal transform);
OnoVal ono_dict_has(OnoVal d, OnoVal key);
OnoVal ono_dict_length(OnoVal d);
OnoVal ono_dict_filter(OnoVal d, OnoVal predicate);
OnoVal ono_dict_to_list(OnoVal d);
OnoVal ono_json_parse(OnoVal s);
OnoVal ono_json_stringify(OnoVal v);
OnoVal ono_json_string(OnoVal s);
OnoVal ono_json_int(OnoVal n);
OnoVal ono_json_float(OnoVal n);
OnoVal ono_json_bool(OnoVal b);
OnoVal ono_json_null(OnoVal unused);
OnoVal ono_json_array(OnoVal items);
OnoVal ono_json_object(OnoVal entries);
OnoVal ono_json_get(OnoVal object, OnoVal key);
OnoVal ono_json_as_string(OnoVal value);
OnoVal ono_json_as_int(OnoVal value);
OnoVal ono_json_as_float(OnoVal value);
OnoVal ono_json_as_bool(OnoVal value);
OnoVal ono_json_as_list(OnoVal value);
OnoVal ono_json_as_object(OnoVal value);
#ifdef __cplusplus
}
#endif
#endif
