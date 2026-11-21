// The libc++ gate (chromium S0): exceptions across a .so, locales, threads, filesystem, format, with libc++ and
// libc++abi.  Usage: gate <UTF-8 locale> <decimal-comma locale>; "-" skips a named-locale check (a builder may
// have no locale data installed: the classic-locale checks always run).
#include <cassert>
#include <charconv>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <filesystem>
#include <format>
#include <fstream>
#include <locale>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>
#include <unistd.h>
struct gate_error : std::runtime_error { using std::runtime_error::runtime_error; };
void gate_throw(const std::string &m);
static int fail = 0;
#define CHECK(c) do { if (!(c)) { std::printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c); fail++; } } while (0)
int main(int argc, char **argv) {
  // 1. exception thrown in thrower.so, caught here by its derived type and by base
  try { gate_throw("x"); CHECK(false); } catch (const gate_error &e) { CHECK(std::string(e.what()) == "from .so: x"); }
  try { gate_throw("y"); } catch (const std::exception &e) { CHECK(std::string(e.what()) == "from .so: y"); }
  // 2. locales: classic, a named UTF-8 locale, ctype and numpunct facets
  std::locale c = std::locale::classic();
  CHECK(std::use_facet<std::ctype<char>>(c).toupper('a') == 'A');
  CHECK(std::isspace(' ', c) && !std::isalpha('1', c));
  if (argc > 1 && std::string(argv[1]) != "-") try {
    std::locale u(argv[1]);
    if (u.name().find("UTF-8") != std::string::npos)
      CHECK(std::use_facet<std::ctype<wchar_t>>(u).toupper(L'\u00e9') == L'\u00c9');
    std::ostringstream os; os.imbue(u); os << 1234567.5;
    std::printf("named locale %s ok: %s\n", u.name().c_str(), os.str().c_str());
  } catch (const std::exception &e) { std::printf("FAIL named locale: %s\n", e.what()); fail++; }
  // a decimal-comma locale: numpunct reads localeconv() under uselocale()
  if (argc > 2 && std::string(argv[2]) != "-") try {
    std::locale de(argv[2]);
    CHECK(std::use_facet<std::numpunct<char>>(de).decimal_point() == ',');
    std::ostringstream os; os.imbue(de); os << 2.5; CHECK(os.str() == "2,5");
    std::istringstream id("7,25"); id.imbue(de); double v = 0; id >> v; CHECK(v == 7.25);
  } catch (const std::exception &e) { std::printf("FAIL decimal-comma locale: %s\n", e.what()); fail++; }
  std::istringstream is("3.25"); is.imbue(c); double d = 0; is >> d; CHECK(d == 3.25);
  // 3. threads, mutex, condition_variable
  std::mutex m; std::condition_variable cv; int n = 0;
  std::vector<std::thread> ts;
  for (int i = 0; i < 8; i++) ts.emplace_back([&] { std::lock_guard g(m); n++; cv.notify_one(); });
  { std::unique_lock l(m); cv.wait(l, [&] { return n == 8; }); }
  for (auto &t : ts) t.join();
  CHECK(n == 8);
  // an exception thrown and caught on another thread
  std::thread([] { try { throw std::logic_error("t"); } catch (const std::logic_error &) { } }).join();
  // 4. filesystem: create, copy (sendfile path), iterate, remove
  namespace fs = std::filesystem;
  fs::path dir = fs::temp_directory_path() / ("s0gate." + std::to_string(::getpid()));
  fs::create_directories(dir);
  { std::ofstream(dir / "a") << "hello"; }
  fs::copy_file(dir / "a", dir / "b");
  CHECK(fs::file_size(dir / "b") == 5);
  int k = 0; for (auto &e : fs::directory_iterator(dir)) { (void)e; k++; } CHECK(k == 2);
  CHECK(fs::remove_all(dir) == 3);
  // 5. format and charconv; the float and long double <cmath> overloads resolve (illumos math_iso.h has its own)
  CHECK(std::ldexp(1.5f, 2) == 6.0f && std::pow(2.0L, 3.0L) == 8.0L && std::abs(-2.5f) == 2.5f);
  CHECK(std::format("{:>6.2f}|{}", 3.14159, 42) == "  3.14|42");
  char buf[32]; auto r = std::to_chars(buf, buf + 32, 0.1); CHECK(std::string(buf, r.ptr) == "0.1");
  std::printf(fail ? "S0 GATE FAILED (%d)\n" : "S0 GATE PASSED\n", fail);
  return fail != 0;
}
