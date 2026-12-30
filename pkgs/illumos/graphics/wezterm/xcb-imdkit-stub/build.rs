// solnix stub: no C to build (the real crate compiles bundled xcb-imdkit C and links libxcb /
// libxcb-util, neither available on X11-free solnix).  Empty so cargo keeps the cc / pkg-config
// build-dependencies that Cargo.lock lists for this crate, without compiling any C.
fn main() {}
