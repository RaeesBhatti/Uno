//! `native:*` platform surface for macOS.

use super::value::*;
use std::fs;
use std::io::Write;

fn need<'a>(args: &'a [OnoVal], n: usize) -> &'a [OnoVal] {
    if args.len() < n {
        panic_msg("native arity");
    }
    args
}

pub fn native_io_print(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    println!("{}", as_str(&a[0]));
    v_printed()
}
pub fn native_io_eprint(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    eprintln!("{}", as_str(&a[0]));
    v_printed()
}
pub fn native_io_write(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    print!("{}", as_str(&a[0]));
    let _ = std::io::stdout().flush();
    v_written()
}
pub fn native_io_ewrite(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    eprint!("{}", as_str(&a[0]));
    let _ = std::io::stderr().flush();
    v_written()
}

pub fn native_fs_read_text(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    match fs::read_to_string(as_str(&a[0])) {
        Ok(s) => v_ok(v_string(&s)),
        Err(e) => v_err(v_io_error(&e.to_string())),
    }
}
pub fn native_fs_write_text(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match fs::write(as_str(&a[0]), as_str(&a[1])) {
        Ok(()) => v_ok(v_written()),
        Err(e) => v_err(v_io_error(&e.to_string())),
    }
}
pub fn native_fs_read_bytes(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    match fs::read(as_str(&a[0])) {
        Ok(b) => v_ok(v_bytes(&b)),
        Err(e) => v_err(v_io_error(&e.to_string())),
    }
}
pub fn native_fs_write_bytes(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 2);
    match &a[1] {
        OnoVal::Bytes(b) => match fs::write(as_str(&a[0]), b.as_ref()) {
            Ok(()) => v_ok(v_written()),
            Err(e) => v_err(v_io_error(&e.to_string())),
        },
        _ => v_err(v_io_error("expected Bytes")),
    }
}
pub fn native_fs_exists(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    if std::path::Path::new(as_str(&a[0])).exists() {
        v_some(v_written())
    } else {
        v_none()
    }
}

pub fn native_env_args(args: &[OnoVal]) -> OnoVal {
    let _ = args;
    let items: Vec<OnoVal> = rt_args().into_iter().map(|s| v_string(&s)).collect();
    v_list(items)
}
pub fn native_env_get(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    match std::env::var(as_str(&a[0])) {
        Ok(v) => v_some(v_string(&v)),
        Err(_) => v_none(),
    }
}

pub fn native_process_exit(args: &[OnoVal]) -> OnoVal {
    let a = need(args, 1);
    std::process::exit(as_int(&a[0]) as i32);
}
