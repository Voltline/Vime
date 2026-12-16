#include "calibration.hpp"
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>

#define CHECK(x) do { if (!(x)) { std::cerr << __LINE__ << ": " #x "\n"; std::exit(1); } } while (false)

using namespace vime;
using namespace std::chrono_literals;
namespace fs = std::filesystem;

int main() {
    KeyBody keys[] = {{'p', 0, 0, 100, 100}, {'o', 100, 0, 100, 100}};
    auto hit = [&](const Calibration &model, double x = 99, unsigned bucket = 0, bool prior = false) {
        return model.resolve(x, 50, bucket, keys[0], keys, 110, [&](char32_t c) { return !prior || c == 'o'; });
    };
    Calibration model;
    CHECK(!hit(model).calibrated);
    CHECK(hit(model, 99, 0, true).corrected);
    CHECK(!hit(model, 50, 0, true).corrected);
    for (int i = 0; i < 20; ++i) {
        model.record({105, 50, 0, keys[1], true});
        model.commit();
        model.record({105, 50, 0, keys[1], false});
        model.backspace();
        model.commit();
    }
    CHECK(!hit(model).calibrated);
    auto now = std::chrono::steady_clock::now();
    auto fix = [&](auto interval) {
        model.record({99, 50, 0, keys[0], false}, now);
        model.backspace(now);
        model.record({150, 50, 0, keys[1], false}, now + interval);
        model.clear();
    };
    for (int i = 0; i < 20; ++i) fix(2s);
    CHECK(!hit(model).calibrated);
    for (int i = 0; i < 20; ++i) fix(1s);
    CHECK(hit(model).calibrated && hit(model).body.letter == 'o');
    CHECK(!hit(model, 80).calibrated);
    for (unsigned bucket : {1, 2, 3, 4, 8, 16}) CHECK(!hit(model, 99, bucket).calibrated);

    // DIFF-055: Non-QWERTY pad buckets (bucket & 8) learn more slowly and contract on interval >= 500ms.
    Calibration pad_model;
    auto pad_fix = [&](auto interval) {
        pad_model.record({99, 50, 8, keys[0], false}, now);
        pad_model.backspace(now);
        pad_model.record({150, 50, 8, keys[1], false}, now + interval);
        pad_model.clear();
    };
    for (int i = 0; i < 20; ++i) pad_fix(1s);
    CHECK(!hit(pad_model, 99, 8).calibrated);
    for (int i = 0; i < 200; ++i) pad_fix(200ms);
    CHECK(hit(pad_model, 99, 8).calibrated && hit(pad_model, 99, 8).body.letter == 'o');
    CHECK(!pad_model.resolve(99, 50, 8, keys[0], keys, 600, [&](char32_t) { return true; }).calibrated);

    auto directory = fs::temp_directory_path() / ("vime-taps-" + std::to_string(getpid()));
    CHECK(fs::create_directory(directory));
    auto path = directory / "profile.touch";
    CHECK(model.flush(path));
    CHECK(fs::file_size(path) == 28);
    Calibration reopened;
    reopened.load(path);
    CHECK(hit(reopened).calibrated);
    std::ofstream(path, std::ios::binary | std::ios::app).put('x');
    Calibration broken;
    broken.load(path);
    CHECK(!hit(broken).calibrated);
    fs::resize_file(path, 28);
    std::fstream(path, std::ios::binary | std::ios::in | std::ios::out).seekp(15).put('x');
    broken.load(path);
    CHECK(!hit(broken).calibrated);
    CHECK(fs::remove(path));
    CHECK(fs::remove(directory));
}
