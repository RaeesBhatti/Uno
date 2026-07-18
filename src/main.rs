//! Binary entry: OS-native argv, managed-panic hook, 64 MiB worker (R-M3-11/13).

use std::ffi::OsString;
use std::io;

fn main() {
    // R-M3-11: Main reads args_os end-to-end — no lossy String conversion
    // before filesystem open or flag routing.
    // R-M2-18 / R-M3-13: 64 MiB >> 500 * worst observed debug frame size.
    // Managed boundary accepts only the closed {0,1,2} exit set (R-M3-11).
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    // Managed boundary accepts only the closed CliExit set — never raw i32
    // (R-M3-11 / AGENTS.md laws 1, 5, 7).
    let code = ono::run_with_managed_worker(
        move || {
            ono::CliExit::from_contract_code(ono::cli::run(ono::cli::CliInvocation {
                args: &args,
                io: ono::cli::CliIo {
                    stdout: &mut io::stdout(),
                    stderr: &mut io::stderr(),
                },
            }))
        },
        &mut io::stdout(),
        &mut io::stderr(),
    );
    std::process::exit(code);
}
