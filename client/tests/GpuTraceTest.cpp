#include "render/GpuTrace.h"
#include <iostream>
#include <iterator>
#include <stdexcept>

using namespace yonder::graphics;
static void require(bool value, const char* message) { if (!value) throw std::runtime_error(message); }
static std::string read(const std::filesystem::path& path) {
    std::ifstream input(path);
    return {std::istreambuf_iterator<char>(input), std::istreambuf_iterator<char>()};
}
int main() {
    const auto dir = std::filesystem::temp_directory_path() /
        ("yonder-trace-test-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    try {
        std::filesystem::create_directory(dir);
        const auto path = dir / "frames.log";
        {
            GpuTrace trace;
            trace.write("disabled");
            require(!std::filesystem::exists(path), "disabled trace created a file");
            require(trace.open(path, 128), "trace open failed");
            trace.write("before-submit");
            require(read(path).find("before-submit") != std::string::npos, "trace was not flushed before submission");
            for (int i = 0; i < 40; ++i) trace.write("record=" + std::to_string(i));
            require(read(path).find("record=39") != std::string::npos, "newest record lost after rotation");
            require(!read(path.string() + ".previous").empty(), "rotation discarded preceding history");
            require(std::filesystem::file_size(path) < 256 &&
                std::filesystem::file_size(path.string() + ".previous") < 256, "trace exceeded rotation bound");
        }
        GpuTrace invalid;
        require(!invalid.open(dir / "missing" / "trace"), "invalid output path silently accepted");
        invalid.write("ignored");
        std::filesystem::remove_all(dir);
        std::cout << "PASS GPU trace flush, rotation and disabled/error handling\n";
    } catch (const std::exception& error) {
        std::filesystem::remove_all(dir);
        std::cerr << error.what() << '\n';
        return 1;
    }
}
