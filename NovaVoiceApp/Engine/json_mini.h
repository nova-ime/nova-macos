// Minimal, strict, UTF-8-safe JSON parser & serializer for stdin/stdout engine protocol.
#pragma once

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

namespace nova_voice {

struct Json {
  enum Type { Null, Bool, Number, String, Array, Object } type = Null;
  bool b = false;
  double num = 0.0;
  std::string str;
  std::vector<Json> arr;
  std::map<std::string, Json> obj;

  static Json null_v() { return Json{}; }
  static Json bool_v(bool v) { Json j; j.type = Bool; j.b = v; return j; }
  static Json num_v(double v) { Json j; j.type = Number; j.num = v; return j; }
  static Json str_v(std::string v) { Json j; j.type = String; j.str = std::move(v); return j; }
  static Json arr_v(std::vector<Json> v = {}) { Json j; j.type = Array; j.arr = std::move(v); return j; }
  static Json obj_v() { Json j; j.type = Object; return j; }

  bool has(const std::string &k) const { return type == Object && obj.count(k) > 0; }
  const Json &at(const std::string &k) const { return obj.at(k); }
  bool get_bool(const std::string &k, bool def = false) const {
    if (!has(k) || obj.at(k).type != Bool) return def;
    return obj.at(k).b;
  }
  int64_t get_int(const std::string &k, int64_t def = 0) const {
    if (!has(k) || obj.at(k).type != Number) return def;
    return static_cast<int64_t>(obj.at(k).num);
  }
  std::string get_str(const std::string &k, const std::string &def = "") const {
    if (!has(k) || obj.at(k).type != String) return def;
    return obj.at(k).str;
  }

  static void escape(const std::string &s, std::string &out) {
    out.push_back('"');
    for (unsigned char c : s) {
      switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\b': out += "\\b"; break;
        case '\f': out += "\\f"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
          if (c < 0x20) {
            char buf[8];
            std::snprintf(buf, sizeof(buf), "\\u%04x", c);
            out += buf;
          } else {
            out.push_back(static_cast<char>(c));
          }
      }
    }
    out.push_back('"');
  }

  void dump_to(std::string &out) const {
    switch (type) {
      case Null: out += "null"; break;
      case Bool: out += (b ? "true" : "false"); break;
      case Number: {
        if (!std::isfinite(num)) { out += "0"; break; }
        char buf[64];
        if (std::floor(num) == num && std::fabs(num) < 1e15) {
          std::snprintf(buf, sizeof(buf), "%lld", static_cast<long long>(num));
        } else {
          std::snprintf(buf, sizeof(buf), "%.6g", num);
        }
        out += buf;
        break;
      }
      case String: escape(str, out); break;
      case Array:
        out.push_back('[');
        for (size_t i = 0; i < arr.size(); ++i) {
          if (i) out.push_back(',');
          arr[i].dump_to(out);
        }
        out.push_back(']');
        break;
      case Object:
        out.push_back('{');
        bool first = true;
        for (const auto &kv : obj) {
          if (!first) out.push_back(',');
          first = false;
          escape(kv.first, out);
          out.push_back(':');
          kv.second.dump_to(out);
        }
        out.push_back('}');
        break;
    }
  }

  std::string dump() const {
    std::string out;
    out.reserve(256);
    dump_to(out);
    return out;
  }

  static Json parse(const std::string &s) {
    size_t i = 0;
    Json v = parse_val(s, i);
    skip_ws(s, i);
    if (i != s.size()) throw std::runtime_error("trailing json");
    return v;
  }

 private:
  static void skip_ws(const std::string &s, size_t &i) {
    while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) ++i;
  }

  static void append_utf8(uint32_t cp, std::string &out) {
    if (cp < 0x80) {
      out.push_back(static_cast<char>(cp));
    } else if (cp < 0x800) {
      out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
      out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
      out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }

  static uint32_t hex4(const std::string &s, size_t &i) {
    if (i + 4 > s.size()) throw std::runtime_error("bad \\u");
    uint32_t v = 0;
    for (int k = 0; k < 4; ++k) {
      char c = s[i++];
      v <<= 4;
      if (c >= '0' && c <= '9') v |= (c - '0');
      else if (c >= 'a' && c <= 'f') v |= (c - 'a' + 10);
      else if (c >= 'A' && c <= 'F') v |= (c - 'A' + 10);
      else throw std::runtime_error("bad hex");
    }
    return v;
  }

  static std::string parse_str(const std::string &s, size_t &i) {
    if (i >= s.size() || s[i] != '"') throw std::runtime_error("expected string");
    ++i;
    std::string out;
    while (i < s.size()) {
      char c = s[i++];
      if (c == '"') return out;
      if (c == '\\') {
        if (i >= s.size()) throw std::runtime_error("eof escape");
        char e = s[i++];
        switch (e) {
          case '"': out.push_back('"'); break;
          case '\\': out.push_back('\\'); break;
          case '/': out.push_back('/'); break;
          case 'b': out.push_back('\b'); break;
          case 'f': out.push_back('\f'); break;
          case 'n': out.push_back('\n'); break;
          case 'r': out.push_back('\r'); break;
          case 't': out.push_back('\t'); break;
          case 'u': {
            uint32_t cp = hex4(s, i);
            if (cp >= 0xD800 && cp <= 0xDBFF && i + 2 <= s.size() && s[i] == '\\' && s[i + 1] == 'u') {
              i += 2;
              uint32_t lo = hex4(s, i);
              cp = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
            }
            append_utf8(cp, out);
            break;
          }
          default: throw std::runtime_error("bad escape");
        }
      } else {
        out.push_back(c);
      }
    }
    throw std::runtime_error("unterminated string");
  }

  static Json parse_val(const std::string &s, size_t &i) {
    skip_ws(s, i);
    if (i >= s.size()) throw std::runtime_error("eof");
    char c = s[i];
    if (c == '"') return str_v(parse_str(s, i));
    if (c == '{') {
      ++i;
      Json j = obj_v();
      skip_ws(s, i);
      if (i < s.size() && s[i] == '}') { ++i; return j; }
      while (true) {
        skip_ws(s, i);
        std::string k = parse_str(s, i);
        skip_ws(s, i);
        if (i >= s.size() || s[i] != ':') throw std::runtime_error("expected :");
        ++i;
        j.obj[std::move(k)] = parse_val(s, i);
        skip_ws(s, i);
        if (i < s.size() && s[i] == ',') { ++i; continue; }
        if (i < s.size() && s[i] == '}') { ++i; return j; }
        throw std::runtime_error("expected } or ,");
      }
    }
    if (c == '[') {
      ++i;
      Json j = arr_v();
      skip_ws(s, i);
      if (i < s.size() && s[i] == ']') { ++i; return j; }
      while (true) {
        j.arr.push_back(parse_val(s, i));
        skip_ws(s, i);
        if (i < s.size() && s[i] == ',') { ++i; continue; }
        if (i < s.size() && s[i] == ']') { ++i; return j; }
        throw std::runtime_error("expected ] or ,");
      }
    }
    if (s.compare(i, 4, "true") == 0) { i += 4; return bool_v(true); }
    if (s.compare(i, 5, "false") == 0) { i += 5; return bool_v(false); }
    if (s.compare(i, 4, "null") == 0) { i += 4; return null_v(); }
    if (c == '-' || (c >= '0' && c <= '9')) {
      const char *start = s.c_str() + i;
      char *end = nullptr;
      double v = std::strtod(start, &end);
      if (end == start) throw std::runtime_error("bad number");
      i = static_cast<size_t>(end - s.c_str());
      return num_v(v);
    }
    throw std::runtime_error("unexpected token");
  }
};

}  // namespace nova_voice
