//! Tell libX11 that more than one thread will use it.
//!
//! GTK runs on the main thread while the global hotkey listener (`rdev`) and
//! paste helpers talk to X11 from worker threads. Without `XInitThreads` called
//! before any other Xlib call, older libX11/libxcb stacks (such as Ubuntu
//! 22.04) abort on concurrent replies with `xcb_xlib_threads_sequence_lost`.

#[link(name = "X11")]
extern "C" {
    fn XInitThreads() -> std::ffi::c_int;
}

pub fn init_threads() {
    // SAFETY: `XInitThreads` has no preconditions beyond running before any
    // other Xlib call, and repeated calls are a harmless no-op.
    unsafe {
        let _ = XInitThreads();
    }
}
