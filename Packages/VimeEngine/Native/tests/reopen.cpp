#include <vime/vime.h>
#include <cstdlib>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>
#include <unistd.h>

namespace fs = std::filesystem;
#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

static std::string read(const fs::path &path) {
    std::ifstream f(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(f), {}};
}
static void write(const fs::path &path, const std::string &value) {
    std::ofstream f(path, std::ios::binary);
    CHECK(f.write(value.data(), value.size()));
}
int main(int argc, char **argv) {
    CHECK(argc == 2);
    char dir[] = "reopen.XXXXXX";
    CHECK(mkdtemp(dir));
    const auto source = fs::path(dir) / "demo.vdict";
    const auto stamp = fs::path(dir) / "vime-native.validation";
    const auto contents = read(argv[1]);
    write(source, contents);
    vime_dictionary *d = nullptr;
    auto open = [&](int status) {
        CHECK(vime_dictionary_map_cached(source.c_str(), dir, &d) == status);
        CHECK((status == VIME_OK) == (d != nullptr));
    };
    open(VIME_OK);
    CHECK(fs::file_size(stamp) > 0 && fs::file_size(stamp) < 256);
    auto original = read(stamp);
    vime_dictionary_close(d);
    open(VIME_OK);
    vime_session *s;
    CHECK(vime_session_create(d, VIME_ZH, &s) == VIME_OK);
    vime_dictionary_close(d);
    // Replace the file atomically. A cached session keeps its old mapping.
    auto changed = contents;
    changed.back() ^= 1;
    auto incoming = fs::path(dir) / "incoming";
    write(incoming, changed);
    fs::rename(incoming, source);
    open(VIME_BAD_DICTIONARY);
    CHECK(read(stamp) == original);
    vime_candidate item{};
    CHECK(vime_type(s, "nihao", 5) == VIME_OK && vime_candidate_at(s, 0, &item) == VIME_OK);
    CHECK(std::string(item.text) == "你好");
    vime_session_destroy(s);
    write(source, contents);
    write(stamp, "damaged");
    open(VIME_OK);
    vime_dictionary_close(d);
    CHECK(read(stamp) != "damaged");
    auto time = fs::last_write_time(source);
    write(source, changed);
    fs::last_write_time(source, time + std::chrono::seconds(1));
    open(VIME_BAD_DICTIONARY);
    write(source, contents.substr(0, contents.size() - 1));
    open(VIME_BAD_DICTIONARY);
    write(source, contents);
    fs::remove(stamp);
    fs::create_symlink("demo.vdict", stamp);
    open(VIME_OK);
    vime_dictionary_close(d);
    CHECK(fs::is_symlink(stamp) && read(source) == contents);
    CHECK(vime_dictionary_map_cached(source.c_str(), source.c_str(), &d) == VIME_OK);
    vime_dictionary_close(d);
    fs::remove_all(dir);
}
