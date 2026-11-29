#pragma once
#include <chrono>
#include <filesystem>
#include <fstream>
#include <string>

namespace yonder::graphics {
// Opt-in CPU journal, flushed before submission. Entries are not proof that a
// GPU command executed. Two bounded files preserve context across a timeout.
class GpuTrace {
    std::filesystem::path path_;
    std::ofstream stream_;
    size_t bytes_ = 0, limit_ = 4 * 1024 * 1024;
    std::chrono::steady_clock::time_point start_ = std::chrono::steady_clock::now();
public:
    bool open(const std::filesystem::path& path, size_t limit = 4 * 1024 * 1024) {
        path_ = path;
        limit_ = limit;
        stream_.open(path_, std::ios::trunc);
        return bool(stream_);
    }
    explicit operator bool() const { return bool(stream_) && stream_.is_open(); }
    void write(const std::string& message) {
        if (!*this) return;
        if (bytes_ >= limit_) {
            stream_.close();
            std::error_code error;
            const auto previous = path_.string() + ".previous";
            std::filesystem::remove(previous, error);
            error.clear();
            std::filesystem::rename(path_, previous, error);
            if (error) return;
            stream_.open(path_, std::ios::trunc);
            bytes_ = 0;
        }
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - start_).count();
        const auto line = std::to_string(ms) + "ms " + message + '\n';
        stream_ << line;
        stream_.flush();
        bytes_ += line.size();
    }
};
}
