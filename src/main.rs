fn main() {
    // R-M2-18: the parser depth limit (500) must fire before any stack limit
    // on every platform. 64 MiB >> 500 * worst observed debug frame size, so
    // deeply nested input yields E0024 (exit 1) rather than SIGSEGV on the
    // default ~8 MiB main-thread stack. Same approach rustc uses.
    let code = std::thread::Builder::new()
        .name("ono".into())
        .stack_size(64 * 1024 * 1024)
        .spawn(|| {
            let args: Vec<String> = std::env::args().skip(1).collect();
            ono::cli::run(&args, &mut std::io::stdout(), &mut std::io::stderr())
        })
        .expect("failed to spawn ono thread")
        .join()
        .unwrap_or_else(|_| {
            // Panic in the worker: mirror a normal main-thread panic exit.
            101
        });
    std::process::exit(code);
}
