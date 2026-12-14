#pragma once
#include "interchange.hpp"
#include <bit>
#include <cmath>
#include <variant>

namespace vime::plist {
constexpr size_t max_bytes = 8 * 1024 * 1024;
constexpr size_t max_objects = 65536;

struct Data { std::string bytes; };
struct Value {
    using Array = std::vector<Value>;
    using Map = std::map<std::string, Value>;
    std::variant<bool, int64_t, double, std::string, Data, Array, Map> value;
    template<class T> const T &as() const { return std::get<T>(value); }
    std::string json() const {
        switch (value.index()) {
            case 0: return as<bool>() ? "true" : "false";
            case 1: return std::to_string(as<int64_t>());
            case 2: {
                auto n = as<double>();
                if (!std::isfinite(n)) throw VIME_INVALID_INPUT;
                char text[48];
                auto converted = std::to_chars(text, text + sizeof(text), n);
                if (converted.ec != std::errc{}) throw VIME_INVALID_INPUT;
                return {text, converted.ptr};
            }
            case 3: return quote(as<std::string>());
            case 5: {
                std::string items;
                for (const auto &it : as<Array>()) add(items, it.json());
                return "[" + items + "]";
            }
            case 6: {
                std::string pairs;
                for (const auto &[k, v] : as<Map>()) add(pairs, quote(k) + ":" + v.json());
                return "{" + pairs + "}";
            }
            default: throw VIME_INVALID_INPUT;
        }
    }
};

// Binary property lists use big-endian offsets and object references.
// Bound expanded bytes as well as references: multiple entries can point to
// the same object. Vime needs only data, numbers, strings, arrays and maps.
class Reader {
    std::string_view file;
    size_t table = 0, count = 0, index_bytes = 0, ref_bytes = 0;
    size_t objects = 0, remaining = max_bytes;

    uint64_t read(size_t at, size_t bytes) const {
        if (!bytes || bytes > 8 || at > file.size() || bytes > file.size() - at) throw VIME_INVALID_INPUT;
        uint64_t n = 0;
        for (unsigned char ch : file.substr(at, bytes)) n = n * 256 + ch;
        return n;
    }
    Value object(size_t id, unsigned depth) {
        if (id >= count || depth > 24 || ++objects > max_objects) throw VIME_INVALID_INPUT;
        size_t at = read(table + index_bytes * id, index_bytes);
        if (at < 8 || at >= table) throw VIME_INVALID_INPUT;
        auto next = [&](size_t n) {
            if (n > table - at) throw VIME_INVALID_INPUT;
            auto value = read(at, n);
            at += n;
            return value;
        };
        unsigned tag = next(1);
        if (tag == 8 || tag == 9) return Value{tag == 9};
        auto type = tag >> 4;
        size_t n = tag & 15;
        if (type == 1 && n <= 3) return Value{int64_t(next(1u << n))};
        if (tag == 0x22) return Value{double(std::bit_cast<float>(uint32_t(next(4))))};
        if (tag == 0x23) return Value{std::bit_cast<double>(next(8))};
        if (n == 15) {
            auto length = next(1);
            if (length < 0x10 || length > 0x13) throw VIME_INVALID_INPUT;
            n = next(1u << (length & 15));
        }
        if (n > max_bytes) throw VIME_INVALID_INPUT;
        if (type >= 4 && type <= 6) {
            size_t size = type == 6 ? n * 2 : n;
            if (size > table - at || size > remaining) throw VIME_INVALID_INPUT;
            remaining -= size;
            auto bytes = file.substr(at, size);
            if (type == 4) return Value{Data{std::string(bytes)}};
            if (type == 6) return Value{utf16(bytes, false)};
            for (unsigned char ch : bytes) if (!ch || ch > 127) throw VIME_INVALID_INPUT;
            return Value{std::string(bytes)};
        }
        if (n > max_objects - objects) throw VIME_INVALID_INPUT;
        if (type == 10) {
            Value::Array array;
            for (size_t i = 0; i < n; ++i) array.push_back(object(next(ref_bytes), depth + 1));
            return Value{std::move(array)};
        }
        if (type == 13) {
            if (n * ref_bytes * 2 > table - at) throw VIME_INVALID_INPUT;
            Value::Map map;
            for (size_t i = 0; i < n; ++i) {
                auto key = object(read(at + i * ref_bytes, ref_bytes), depth + 1).as<std::string>();
                auto v = object(read(at + (i + n) * ref_bytes, ref_bytes), depth + 1);
                if (!map.emplace(std::move(key), std::move(v)).second) throw VIME_INVALID_INPUT;
            }
            return Value{std::move(map)};
        }
        throw VIME_INVALID_INPUT;
    }
public:
    explicit Reader(std::string_view data) : file(data) {}
    Value parse() {
        if (file.size() < 42 || file.size() > max_bytes || !file.starts_with("bplist00")) throw VIME_INVALID_INPUT;
        size_t trailer = file.size() - 32;
        index_bytes = read(trailer + 6, 1);
        ref_bytes = read(trailer + 7, 1);
        count = read(trailer + 8, 8);
        table = read(trailer + 24, 8);
        if (!count || count > max_objects || !index_bytes || index_bytes > 8 || !ref_bytes || ref_bytes > 8 ||
            table < 9 || table > trailer || count * index_bytes != trailer - table) throw VIME_INVALID_INPUT;
        return object(read(trailer + 16, 8), 0);
    }
};

class Writer {
    std::string output = "bplist00";
    std::vector<uint32_t> offsets;
    void put(uint64_t value, int bytes) {
        for (int i = bytes - 1; i >= 0; --i) output += char(value >> (8 * i));
    }
    void length(uint8_t marker, size_t size) {
        if (size > max_bytes) throw VIME_OUT_OF_RANGE;
        output += char(marker | std::min<size_t>(size, 15));
        if (size >= 15) { put(0x12, 1); put(size, 4); }
    }
    size_t object(const Value &v, unsigned depth) {
        if (depth > 24 || offsets.size() >= max_objects) throw VIME_OUT_OF_RANGE;
        size_t id = offsets.size();
        offsets.push_back(0);
        std::vector<size_t> refs;
        if (auto array = std::get_if<Value::Array>(&v.value))
            for (auto &entry : *array) refs.push_back(object(entry, depth + 1));
        if (auto map = std::get_if<Value::Map>(&v.value)) {
            for (auto &entry : *map) refs.push_back(object(Value{entry.first}, depth + 1));
            for (auto &entry : *map) refs.push_back(object(entry.second, depth + 1));
        }
        if (output.size() > max_bytes) throw VIME_OUT_OF_RANGE;
        offsets[id] = uint32_t(output.size());
        switch (v.value.index()) {
            case 0: put(v.as<bool>() ? 9 : 8, 1); break;
            case 1: put(0x13, 1); put(uint64_t(v.as<int64_t>()), 8); break;
            case 2:
                if (!std::isfinite(v.as<double>())) throw VIME_INVALID_INPUT;
                put(0x23, 1); put(std::bit_cast<uint64_t>(v.as<double>()), 8); break;
            case 3: {
                std::u32string chars;
                if (!decode(v.as<std::string>(), chars)) throw VIME_INVALID_INPUT;
                size_t units = chars.size();
                for (auto c : chars) if (c > 65535) ++units;
                length(0x60, units);
                for (auto c : chars) {
                    if (c > 65535) {
                        c -= 65536;
                        put(0xd800 + (c >> 10), 2);
                        c = 0xdc00 + (c & 1023);
                    }
                    put(c, 2);
                }
                break;
            }
            case 4: length(0x40, v.as<Data>().bytes.size()); output += v.as<Data>().bytes; break;
            case 5: length(0xa0, refs.size()); break;
            case 6: length(0xd0, refs.size() / 2); break;
        }
        for (auto ref : refs) put(ref, 4);
        return id;
    }
public:
    std::string encode(const Value &v) {
        auto root = object(v, 0);
        auto table = output.size();
        for (auto offset : offsets) put(offset, 4);
        put(0, 6); put(4, 1); put(4, 1);
        put(offsets.size(), 8); put(root, 8); put(table, 8);
        if (output.size() > max_bytes) throw VIME_OUT_OF_RANGE;
        return std::move(output);
    }
};
} // namespace vime::plist
