// thrower.so: throws a std::runtime_error subclass across the shared-object boundary.
#include <stdexcept>
#include <string>
struct gate_error : std::runtime_error { using std::runtime_error::runtime_error; };
extern "C++" void gate_throw(const std::string &m) { throw gate_error("from .so: " + m); }
